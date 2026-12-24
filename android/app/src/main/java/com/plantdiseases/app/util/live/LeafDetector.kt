package com.plantdiseases.app.util.live

import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import com.plantdiseases.app.util.PilResize
import org.json.JSONObject
import org.tensorflow.lite.schema.TensorType
import org.tensorflow.lite.support.metadata.MetadataExtractor
import com.google.ai.edge.litert.Accelerator
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import kotlin.math.max
import kotlin.math.min

data class DetectorConfig(
    val inputSize: Int,
    val mean: FloatArray,
    val std: FloatArray,
    val outputSemantics: String,
    val scoreThreshold: Float,
    val nmsIouThreshold: Float,
    val maxDetections: Int,
)

data class DetectorLetterbox(
    val sourceWidth: Int,
    val sourceHeight: Int,
    val inputSize: Int,
    val resizedWidth: Int,
    val resizedHeight: Int,
    val padLeft: Int,
    val padTop: Int,
) {
    fun restore(box: FloatArray): Box {
        require(box.size >= 4)
        return restore(box[0], box[1], box[2], box[3])
    }

    internal fun restore(left: Float, top: Float, right: Float, bottom: Float): Box {
        val x1 = ((left * inputSize - padLeft) / resizedWidth).coerceIn(0f, 1f)
        val y1 = ((top * inputSize - padTop) / resizedHeight).coerceIn(0f, 1f)
        val x2 = ((right * inputSize - padLeft) / resizedWidth).coerceIn(0f, 1f)
        val y2 = ((bottom * inputSize - padTop) / resizedHeight).coerceIn(0f, 1f)
        return Box(min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2))
    }
}

object DetectorMath {
    fun letterbox(width: Int, height: Int, inputSize: Int): DetectorLetterbox {
        require(width > 0 && height > 0 && inputSize > 0)
        val scale = min(inputSize.toDouble() / width, inputSize.toDouble() / height)
        val resizedWidth = max(1, kotlin.math.round(width * scale).toInt())
        val resizedHeight = max(1, kotlin.math.round(height * scale).toInt())
        return DetectorLetterbox(
            width,
            height,
            inputSize,
            resizedWidth,
            resizedHeight,
            (inputSize - resizedWidth) / 2,
            (inputSize - resizedHeight) / 2,
        )
    }

    /** Convert the notebook's YOLO cx/cy/width/height pixel row to source space. */
    internal fun restoreCxcywhPixels(letterbox: DetectorLetterbox, values: FloatArray): Box {
        require(values.size >= 4 && values.take(4).all { it.isFinite() })
        return restoreCxcywhPixels(letterbox, values[0], values[1], values[2], values[3])
    }

    private fun restoreCxcywhPixels(
        letterbox: DetectorLetterbox,
        centerX: Float,
        centerY: Float,
        width: Float,
        height: Float,
    ): Box {
        val size = letterbox.inputSize.toFloat()
        val halfWidth = width / (2f * size)
        val halfHeight = height / (2f * size)
        return letterbox.restore(
            centerX / size - halfWidth,
            centerY / size - halfHeight,
            centerX / size + halfWidth,
            centerY / size + halfHeight,
        )
    }

    internal fun iou(a: Box, b: Box): Float {
        val left = max(a.left, b.left)
        val top = max(a.top, b.top)
        val right = min(a.right, b.right)
        val bottom = min(a.bottom, b.bottom)
        val intersection = max(0f, right - left) * max(0f, bottom - top)
        val union = a.width * a.height + b.width * b.height - intersection
        return if (union > 0f) intersection / union else 0f
    }

    /** Sort the private decode list in place. Scratch results expire on the next region. */
    internal class RegionNms {
        private val accepted = ArrayList<LeafDetection>()
        private val kept = ArrayList<LeafDetection>()

        fun run(values: FloatArray, box: DetectorLetterbox, config: DetectorConfig): List<LeafDetection> {
            accepted.clear()
            kept.clear()
            decode(values, box, config.scoreThreshold, accepted)
            suppress(accepted, config.nmsIouThreshold, config.maxDetections, kept)
            return kept
        }
    }

    private val byScore = Comparator<LeafDetection> { a, b -> b.score.compareTo(a.score) }

    internal fun nms(
        detections: List<LeafDetection>,
        iouThreshold: Float,
        maxDetections: Int,
    ): List<LeafDetection> {
        val keep = ArrayList<LeafDetection>(min(maxDetections, detections.size))
        suppress(detections.toMutableList(), iouThreshold, maxDetections, keep)
        return keep
    }

    private fun suppress(
        detections: MutableList<LeafDetection>,
        iouThreshold: Float,
        maxDetections: Int,
        keep: MutableList<LeafDetection>,
    ) {
        require(iouThreshold in 0f..1f && maxDetections > 0)
        detections.sortWith(byScore)
        for (candidate in detections) {
            if (keep.none { iou(it.box, candidate.box) > iouThreshold }) {
                keep += candidate
                if (keep.size == maxDetections) break
            }
        }
    }

    /** Decode contiguous [cx, cy, width, height, score] rows from the graph. */
    internal fun decode(
        values: FloatArray,
        letterbox: DetectorLetterbox,
        scoreThreshold: Float,
        accepted: MutableList<LeafDetection> = ArrayList(),
    ): List<LeafDetection> {
        require(values.size % 5 == 0)
        for (offset in values.indices step 5) {
            val score = values[offset + 4]
            val cx = values[offset]
            val cy = values[offset + 1]
            val width = values[offset + 2]
            val height = values[offset + 3]
            if (
                score !in scoreThreshold..1f ||
                !cx.isFinite() ||
                !cy.isFinite() ||
                !width.isFinite() ||
                !height.isFinite()
            ) {
                continue
            }
            if (width <= 0f || height <= 0f) continue
            val restored = restoreCxcywhPixels(letterbox, cx, cy, width, height)
            if (restored.valid) accepted += LeafDetection(restored, score)
        }
        return accepted
    }
}

/** Reuse the direct NHWC buffer and per-channel normalization tables for the pass. */
internal class DetectorInput(config: DetectorConfig) {
    private val size = config.inputSize
    private val buffer = ByteBuffer.allocateDirect(4 * size * size * 3).order(ByteOrder.nativeOrder())
    private val floats = buffer.asFloatBuffer()
    private val rgb = FloatArray(size * 3)
    private val normalized = Array(3) { channel ->
        FloatArray(256) { (it / 255f - config.mean[channel]) / config.std[channel] }
    }

    fun write(resized: IntArray, box: DetectorLetterbox): ByteBuffer {
        require(box.inputSize == size && resized.size == box.resizedWidth * box.resizedHeight)
        buffer.clear()
        floats.clear()
        var index = 0
        for (row in 0 until size) {
            val inside = row - box.padTop in 0 until box.resizedHeight
            var offset = 0
            for (column in 0 until size) {
                val pixel = if (inside && column - box.padLeft in 0 until box.resizedWidth) {
                    resized[index++]
                } else {
                    0x727272 // PIL letterbox uses grey 114.
                }
                rgb[offset++] = normalized[0][pixel shr 16 and 255]
                rgb[offset++] = normalized[1][pixel shr 8 and 255]
                rgb[offset++] = normalized[2][pixel and 255]
            }
            floats.put(rgb)
        }
        buffer.rewind()
        return buffer
    }
}

/** Resize plans depend on frame geometry and the selected graph, never on a particular leaf. */
private class DetectorFrame(val width: Int, val height: Int, val config: DetectorConfig, val timing: DetectorTiming) {
    private val regions = LeafTiles(width, height)
    private val input = DetectorInput(config)
    private val nms = DetectorMath.RegionNms()
    private val whole = Region(regions.frame)
    private val corner = Region(regions.corners.first())

    private inner class Region(tile: LeafTile) {
        val box = DetectorMath.letterbox(tile.width, tile.height, config.inputSize)
        val plan = PilResize.Plan(tile.width, tile.height, box.resizedWidth, box.resizedHeight)
    }

    fun detect(pixels: IntArray, runner: DetectorRunner, accelerated: Boolean, tiled: Boolean): List<LeafDetection> =
        regions.merge(accelerated, config.nmsIouThreshold, tiled) { tile ->
            val region = if (tile === regions.frame) whole else corner
            val start = SystemClock.elapsedRealtimeNanos()
            val resized = region.plan.resize(pixels, width, tile.y * width + tile.x)
            val tensor = input.write(resized, region.box)
            val prepared = SystemClock.elapsedRealtimeNanos()
            val values = runner.run(tensor)
            val inference = SystemClock.elapsedRealtimeNanos() - prepared
            timing.runnerNs += inference
            timing.inferenceSamples.addNanos(inference)
            timing.prepareNs += prepared - start
            val decoded = SystemClock.elapsedRealtimeNanos()
            val result = nms.run(values, region.box, config)
            timing.decodeSamples.addNanos(SystemClock.elapsedRealtimeNanos() - decoded)
            result
        }
}

internal class DetectorTiming {
    var prepareNs = 0L
    var runnerNs = 0L
    val inferenceSamples = TimingSamples()
    val decodeSamples = TimingSamples()
    val frameSamples = TimingSamples()
}

/** Optional LiteRT detector. Any graph/sidecar mismatch returns no detector. */
class LeafDetector internal constructor(private val selection: DetectorSelection) {
    internal val timing = DetectorTiming()
    val inputSize get() = selection.graph.config.inputSize
    val modelVersion get() = selection.graph.bundle.version
    val delegate get() = selection.target.name.lowercase()
    val fallbackReason get() = selection.fallbackReason
    private var frame: DetectorFrame? = null
    private var scratch = IntArray(0)

    @Synchronized
    fun detect(bitmap: Bitmap, uprightPixels: IntArray? = null, tiled: Boolean = false): List<LeafDetection> {
        val width = bitmap.width
        val height = bitmap.height
        if (width <= 0 || height <= 0) return emptyList()
        val pixels = uprightPixels ?: run {
            if (scratch.size < width * height) scratch = IntArray(width * height)
            bitmap.getPixels(scratch, 0, width, 0, 0, width, height)
            scratch
        }
        val start = SystemClock.elapsedRealtimeNanos()
        val detections = selection.detect { graph, runner ->
            val previous = frame
            val current = if (previous == null || previous.width != width || previous.height != height || previous.config !== graph.config) {
                DetectorFrame(width, height, graph.config, timing).also { frame = it }
            } else {
                previous
            }
            current.detect(pixels, runner, selection.target != Accelerator.CPU, tiled)
        }
        // A failed GPU attempt and the whole-frame CPU retry are one update.
        timing.frameSamples.addNanos(SystemClock.elapsedRealtimeNanos() - start)
        return detections
    }

    @Synchronized
    fun close() {
        selection.close()
        frame = null
        scratch = IntArray(0)
    }

    companion object {
        private const val TAG = "LeafDetector"

        /**
         * [verifiedLarge] says that the 640 px graph is installed too. It is used only when it belongs
         * to the same bundle. [onFailure] gets the reason for the report when no graph can run.
         */
        fun create(
            context: Context,
            inputSize: Int = 320,
            verifiedLarge: Boolean = false,
            onFailure: (String) -> Unit = {},
        ): LeafDetector? {
            val cpu = load(context, inputSize) ?: return null
            val fast = when {
                inputSize == 640 -> cpu
                verifiedLarge -> load(context, 640)?.takeIf { cpu.matches(it) }
                else -> null
            }
            val selection = DetectorSelection(
                context.getSharedPreferences("live_accelerators", Context.MODE_PRIVATE),
                cpu,
                fast,
            ) { graph, target -> DetectorRuntime.open(context, graph, target) }
            if (selection.advance()) return LeafDetector(selection)
            selection.fallbackReason?.let(onFailure)
            return null
        }

        private fun load(context: Context, size: Int): DetectorGraph? {
            val bundle = LiveModelManager.verifiedBundle(context, size) ?: return null
            return try {
                val sidecar = JSONObject(bundle.classesFile.readText())
                val config = parseConfig(sidecar, size)
                val partner = sidecar.getJSONObject("graph_sha256").getString(if (size == 320) "640" else "320")
                val count = RandomAccessFile(bundle.modelFile, "r").use { file ->
                    val bytes = file.channel.map(FileChannel.MapMode.READ_ONLY, 0, file.length())
                    validateContract(MetadataExtractor(bytes), size)
                }
                DetectorGraph(bundle, config, count, partner.lowercase())
            } catch (error: Exception) {
                Log.w(TAG, "Invalid live graph", error)
                null
            }
        }

        private fun parseConfig(sidecar: JSONObject, inputSize: Int): DetectorConfig {
            require(sidecar.optString("model_family") == "live_detector")
            val training = sidecar.getJSONObject("training")
            require(training.getInt("img_size") == inputSize)
            val inference = sidecar.getJSONObject("inference")
            require(inference.optString("layout") == "NHWC")
            val outputSemantics = inference.optString("output_semantics")
            require(outputSemantics == "boxes_cxcywh_score_pixels")
            fun triple(key: String): FloatArray {
                val array = inference.getJSONArray(key)
                require(array.length() == 3)
                return FloatArray(3) { array.getDouble(it).toFloat() }
            }
            val detector = sidecar.optJSONObject("detector") ?: JSONObject()
            return DetectorConfig(
                inputSize,
                triple("normalize_mean"),
                triple("normalize_std").also { require(it.all { value -> value > 0f }) },
                outputSemantics,
                detector.optDouble("score_threshold", 0.35).toFloat().also { require(it in 0f..1f) },
                detector.optDouble("nms_iou_threshold", 0.5).toFloat().also { require(it in 0f..1f) },
                detector.optInt("max_detections", 32).also { require(it in 1..256) },
            )
        }

        private fun validateContract(graph: MetadataExtractor, inputSize: Int): Int {
            require(graph.inputTensorCount == 1 && graph.outputTensorCount == 1)
            require(graph.getInputTensorType(0) == TensorType.FLOAT32)
            require(graph.getOutputTensorType(0) == TensorType.FLOAT32)
            require(graph.getInputTensorShape(0).contentEquals(intArrayOf(1, inputSize, inputSize, 3)))
            val shape = graph.getOutputTensorShape(0)
            require(outputShapeMatches(shape, inputSize))
            return shape[1] * shape[2]
        }

        internal fun outputShapeMatches(shape: IntArray, inputSize: Int): Boolean {
            val expectedRows = when (inputSize) {
                320 -> 2100
                640 -> 8400
                else -> return false
            }
            return shape.contentEquals(intArrayOf(1, expectedRows, 5))
        }
    }
}
