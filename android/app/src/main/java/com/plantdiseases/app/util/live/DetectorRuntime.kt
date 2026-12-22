package com.plantdiseases.app.util.live

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.util.Log
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.Environment
import com.google.ai.edge.litert.TensorBuffer
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

internal data class DetectorGraph(
    val bundle: LiveModelManager.InstalledBundle,
    val config: DetectorConfig,
    val outputFloats: Int,
    val partnerSha: String,
) {
    fun matches(other: DetectorGraph): Boolean =
        bundle.version == other.bundle.version &&
            partnerSha == other.bundle.modelSha256 &&
            other.partnerSha == bundle.modelSha256
}

internal interface DetectorRunner : AutoCloseable {
    /** The returned array belongs to the runner and expires at the next call. */
    fun run(input: ByteBuffer): FloatArray
}

/** Create, run and release on the same single-thread executor, in both camera modes. */
internal class DetectorRuntime private constructor(
    private val environment: Environment,
    private val model: CompiledModel,
    count: Int,
) : DetectorRunner {
    private var inputs = emptyList<TensorBuffer>()
    private var outputs = emptyList<TensorBuffer>()
    private val result = FloatArray(count)
    private val bytes = ByteBuffer.allocateDirect(count * Float.SIZE_BYTES).order(ByteOrder.nativeOrder())
    private val floats = bytes.asFloatBuffer()

    private fun allocate() {
        inputs = model.createInputBuffers(0)
        outputs = model.createOutputBuffers(0)
        check(inputs.size == 1 && outputs.size == 1)
    }

    override fun run(input: ByteBuffer): FloatArray {
        input.rewind()
        inputs.single().write(input)
        model.run(inputs, outputs, 0)
        bytes.clear()
        outputs.single().read(bytes)
        floats.rewind()
        floats.get(result)
        // One bad value makes the sum bad too. The values themselves are far too small to overflow it.
        var sum = 0f
        for (value in result) sum += value
        check(sum.isFinite()) { "Non-finite detector output" }
        return result
    }

    override fun close() {
        outputs.forEach { runCatching { it.close() } }
        inputs.forEach { runCatching { it.close() } }
        runCatching { model.close() }
        runCatching { environment.close() }
    }

    companion object {
        /** The runtime closes both from here on. Its own buffers can still fail to allocate. */
        private fun own(environment: Environment, model: CompiledModel, count: Int): DetectorRuntime = try {
            DetectorRuntime(environment, model, count)
        } catch (error: Throwable) {
            runCatching { model.close() }
            runCatching { environment.close() }
            throw error
        }

        fun open(context: Context, graph: DetectorGraph, target: Accelerator): DetectorRuntime {
            val environment = Environment.create(context)
            val model = try {
                if (target != Accelerator.CPU) {
                    check(target in environment.getAvailableAccelerators()) { "Accelerator unavailable: $target" }
                }
                val options = CompiledModel.Options(target).apply {
                    if (target == Accelerator.CPU) {
                        // LiteRT 2.5 CpuOptions exposes numThreads, xnnPackFlags
                        // and the weight-cache path. Null flags select its
                        // XNNPACK implementation without an extra native copy.
                        cpuOptions = CompiledModel.CpuOptions(CpuThreadRule.choose(Runtime.getRuntime().availableProcessors()), null, null)
                    } else {
                        disableAutoFallbackToCpu()
                        val cache = File(context.noBackupFilesDir, "litert-gpu").apply { mkdirs() }
                        gpuOptions = CompiledModel.GpuOptions().copy(
                            precision = CompiledModel.GpuOptions.Precision.FP16,
                            serializationDir = cache.absolutePath,
                            modelCacheKey = "${graph.bundle.modelSha256}-${graph.config.inputSize}",
                            serializeProgramCache = true,
                            // The camera view and the boxes are drawn on the same GPU. A long
                            // detector run must let their short draws pass, not the reverse.
                            priority = CompiledModel.GpuOptions.Priority.LOW,
                        )
                    }
                }
                CompiledModel.create(graph.bundle.modelFile.absolutePath, options, environment)
            } catch (error: Throwable) {
                environment.close()
                throw error
            }
            val runtime = own(environment, model, graph.outputFloats)
            try {
                // A successful graph creation is not proof that every operation
                // stayed on the requested delegate.
                if (target != Accelerator.CPU) check(model.isNonCpuFullyAccelerated())
                runtime.allocate()
                return runtime
            } catch (error: Throwable) {
                runtime.close()
                throw error
            }
        }
    }
}

/**
 * Picks the first graph and processor that work: the large graph on the GPU, the small one on the
 * GPU, then the CPU. Successful probes are remembered for the exact sidecar, failures even across a
 * sidecar update, and a GPU too slow for the large graph for a day.
 */
internal class DetectorSelection(
    private val prefs: SharedPreferences,
    small: DetectorGraph?,
    large: DetectorGraph?,
    gpu: Boolean = true,
    private val nanos: () -> Long = System::nanoTime,
    private val wallClock: () -> Long = System::currentTimeMillis,
    private val open: (DetectorGraph, Accelerator) -> DetectorRunner,
) {
    private class Option(val graph: DetectorGraph, val target: Accelerator)

    private val options = listOfNotNull(
        large?.takeIf { gpu }?.let { Option(it, Accelerator.GPU) },
        small?.takeIf { gpu }?.let { Option(it, Accelerator.GPU) },
        (small ?: large)?.let { Option(it, Accelerator.CPU) },
    )
    private var next = 0

    @Volatile
    lateinit var target: Accelerator
        private set

    @Volatile
    lateinit var graph: DetectorGraph
        private set

    @Volatile
    var fallbackReason: String? = null
        private set
    private var current: DetectorRunner? = null

    /** False once every option has failed. */
    val usable get() = current != null

    private val key get() = "${Build.FINGERPRINT}:${graph.bundle.modelSha256}:$target:$OPTIONS"

    fun advance(): Boolean {
        while (next < options.size) {
            val option = options[next++]
            graph = option.graph
            target = option.target
            // Only the large graph has a smaller one to fall back to on the GPU.
            val smaller = target == Accelerator.GPU && options[next].target == Accelerator.GPU
            val known = known(smaller)
            if (known != null) {
                fallbackReason = known
                continue
            }
            try {
                val runner = open(graph, target)
                current = runner
                if (prefs.getString(key, null) != graph.bundle.classesSha256) {
                    probe(runner)
                    prefs.edit().putString(key, graph.bundle.classesSha256).apply()
                }
                if (target == Accelerator.CPU || !warm(runner) || !smaller) return true
                fallbackReason = SLOW_REASON
                prefs.edit().putLong("$key$SLOW", wallClock()).apply()
                close()
            } catch (error: Exception) {
                reject(error)
            } catch (error: LinkageError) {
                reject(error)
            }
        }
        return false
    }

    /** Why an earlier scan gave this option up, or null when it is worth a try. */
    private fun known(smaller: Boolean): String? = when {
        prefs.getString(key, null) == FAILED -> "${target.name.lowercase()}_cached_failure"
        smaller && wallClock() - prefs.getLong("$key$SLOW", 0L) in 0 until SLOW_FOR_MS -> SLOW_REASON
        else -> null
    }

    /** The first run on a GPU is slow on every phone. Returns whether the next ones are too. */
    private fun warm(runner: DetectorRunner): Boolean {
        val input = sample()
        runner.run(input)
        var best = Long.MAX_VALUE
        repeat(2) {
            val start = nanos()
            runner.run(input)
            best = minOf(best, nanos() - start)
        }
        return best > SLOW_RUN_NANOS
    }

    private fun sample(): ByteBuffer {
        val size = graph.config.inputSize
        val pixels = IntArray(size * size) { index ->
            val x = index % size
            val y = index / size
            ((x * 17 + y * 3 and 255) shl 16) or ((x * x + y * 5 and 255) shl 8) or (x * y + 7 and 255)
        }
        return DetectorInput(graph.config).write(pixels, DetectorMath.letterbox(size, size, size))
    }

    private fun probe(candidate: DetectorRunner) {
        val input = sample()
        val values = candidate.run(input)
        if (target == Accelerator.CPU) {
            check(values.size == graph.outputFloats && values.all { it.isFinite() })
        } else {
            open(graph, Accelerator.CPU).use { reference ->
                input.rewind()
                check(agrees(reference.run(input), values, graph.config)) { "Detector parity check failed" }
            }
        }
    }

    /** Retry the entire image on the next backend. Never mix parts from two graph sizes. */
    fun <T> detect(block: (DetectorGraph, DetectorRunner) -> T): T {
        do {
            val runner = current ?: break
            try {
                return block(graph, runner)
            } catch (error: Exception) {
                reject(error)
            } catch (error: LinkageError) {
                reject(error)
            }
        } while (advance())
        error("No live detector backend left")
    }

    private fun reject(error: Throwable) {
        fallbackReason = "${target.name.lowercase()}_${error::class.simpleName ?: "failed"}"
        Log.w("LeafDetector", "$target unavailable for ${graph.config.inputSize}", error)
        // There is nothing behind the CPU, so it gets a new chance in every scan.
        if (target != Accelerator.CPU) prefs.edit().putString(key, FAILED).apply()
        close()
    }

    fun close() {
        current?.close()
        current = null
    }

    companion object {
        private const val FAILED = "failed"

        /** Bump when the delegate options change, so cached probes run again. */
        private const val OPTIONS = "fp16-2"

        /** With one extra run on a part of the image, seven updates a second need runs below this. */
        private const val SLOW_RUN_NANOS = 100_000_000L
        private const val SLOW = ":slow"
        private const val SLOW_REASON = "gpu_slow_640"
        private const val SLOW_FOR_MS = 24 * 60 * 60 * 1_000L

        // FP16 convolution accumulation and sigmoid rounding can move scores by several
        // half-precision ULPs. Allow one probability point, but no changed NMS decisions.
        internal fun agrees(cpu: FloatArray, candidate: FloatArray, config: DetectorConfig): Boolean {
            if (cpu.size != candidate.size || cpu.isEmpty() || cpu.size % 5 != 0) return false
            for (i in cpu.indices) {
                if (!cpu[i].isFinite() || !candidate[i].isFinite()) return false
                if (i % 5 == 4) {
                    if (cpu[i] !in 0f..1f || candidate[i] !in 0f..1f) return false
                    if (abs(cpu[i] - candidate[i]) > 0.01f) return false
                }
            }
            val size = config.inputSize
            val box = DetectorMath.letterbox(size, size, size)
            fun kept(values: FloatArray) = DetectorMath.nms(
                DetectorMath.decode(values, box, config.scoreThreshold),
                config.nmsIouThreshold,
                config.maxDetections,
            )
            val expected = kept(cpu)
            val actual = kept(candidate).toMutableList()
            if (expected.size != actual.size) return false
            for (leaf in expected) {
                val match = actual.maxByOrNull { it.box.iou(leaf.box) } ?: return false
                if (match.box.iou(leaf.box) < 0.95f) return false
                actual.remove(match)
            }
            return true
        }
    }
}
