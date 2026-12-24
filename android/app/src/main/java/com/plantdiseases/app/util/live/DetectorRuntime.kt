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

/** Create, run and release on the same single-thread executor, including on an AR pass. */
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
        check(result.all { it.isFinite() }) { "Non-finite detector output" }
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
                            priority = CompiledModel.GpuOptions.Priority.HIGH,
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
 * Cache successful probes for the exact sidecar, and failures even across a sidecar update. A CPU
 * failure is never cached: nothing comes after the CPU, so the next pass must try it again.
 */
internal class DetectorSelection(
    private val prefs: SharedPreferences,
    private val cpu: DetectorGraph,
    private val fast: DetectorGraph?,
    private val open: (DetectorGraph, Accelerator) -> DetectorRunner,
) {
    private val order = listOf(Accelerator.GPU, Accelerator.CPU).iterator()
    lateinit var target: Accelerator
        private set
    lateinit var graph: DetectorGraph
        private set
    var fallbackReason: String? = null
        private set
    private var current: DetectorRunner? = null

    private val key get() = "${Build.FINGERPRINT}:${graph.bundle.modelSha256}:$target:$OPTIONS"

    fun advance(): Boolean {
        while (order.hasNext()) {
            target = order.next()
            graph = if (target == Accelerator.CPU) cpu else fast ?: continue
            val previous = prefs.getString(key, null)
            if (previous == FAILED && target != Accelerator.CPU) {
                fallbackReason = "${target.name.lowercase()}_cached_failure"
                continue
            }
            try {
                val runner = open(graph, target)
                current = runner
                if (previous != graph.bundle.classesSha256) {
                    probe(runner)
                    prefs.edit().putString(key, graph.bundle.classesSha256).apply()
                }
                return true
            } catch (error: Exception) {
                reject(error)
            } catch (error: LinkageError) {
                reject(error)
            }
        }
        return false
    }

    private fun probe(candidate: DetectorRunner) {
        val config = graph.config
        val size = config.inputSize
        val pixels = IntArray(size * size) { index ->
            val x = index % size
            val y = index / size
            ((x * 17 + y * 3 and 255) shl 16) or ((x * x + y * 5 and 255) shl 8) or (x * y + 7 and 255)
        }
        val input = DetectorInput(config).write(pixels, DetectorMath.letterbox(size, size, size))
        val values = candidate.run(input)
        if (target == Accelerator.CPU) {
            check(values.size == graph.outputFloats && values.all { it.isFinite() })
        } else {
            open(graph, Accelerator.CPU).use { reference ->
                input.rewind()
                check(agrees(reference.run(input), values, config)) { "Detector parity check failed" }
            }
        }
    }

    /** Retry the entire frame on the next backend. Never mix tiles from two graph sizes. */
    fun detect(block: (DetectorGraph, DetectorRunner) -> List<LeafDetection>): List<LeafDetection> {
        do {
            val runner = current ?: return emptyList()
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
        private const val OPTIONS = "fp16-1"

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
