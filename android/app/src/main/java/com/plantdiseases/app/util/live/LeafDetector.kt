package com.plantdiseases.app.util.live

import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import org.json.JSONObject
import org.tensorflow.lite.schema.TensorType
import org.tensorflow.lite.support.metadata.MetadataExtractor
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
    private val line = FloatArray(size * 3)
    private val normalized = Array(3) { channel ->
        FloatArray(256) { (it / 255f - config.mean[channel]) / config.std[channel] }
    }
    private var padded: DetectorLetterbox? = null

    fun write(resized: IntArray, box: DetectorLetterbox): ByteBuffer {
        require(box.inputSize == size && resized.size >= box.resizedWidth * box.resizedHeight)
        // More than half of the input of a tall picture is padding, and it never changes.
        if (padded != box) {
            pad()
            padded = box
        }
        val (red, green, blue) = normalized
        val width = box.resizedWidth
        var index = 0
        for (row in 0 until box.resizedHeight) {
            var offset = 0
            for (column in 0 until width) {
                val pixel = resized[index++]
                line[offset] = red[pixel shr 16 and 255]
                line[offset + 1] = green[pixel shr 8 and 255]
                line[offset + 2] = blue[pixel and 255]
                offset += 3
            }
            floats.position(((box.padTop + row) * size + box.padLeft) * 3)
            floats.put(line, 0, width * 3)
        }
        buffer.rewind()
        return buffer
    }

    /** PIL letterbox uses grey 114. */
    private fun pad() {
        for (i in line.indices) line[i] = normalized[i % 3][114]
        floats.clear()
        repeat(size) { floats.put(line) }
    }
}

/** One part of an image as one graph wants it. Filled on one thread, then run on another. */
internal class DetectorTensor(private val config: DetectorConfig) {
    private val input = DetectorInput(config)
    private var pixels = IntArray(0)
    var tile = LeafTile(0, 0, 1, 1)
        private set
    var box = DetectorMath.letterbox(1, 1, config.inputSize)
        private set
    lateinit var bytes: ByteBuffer
        private set

    fun fill(image: LiveImage, part: LeafTile) {
        box = DetectorMath.letterbox(part.width, part.height, config.inputSize)
        val size = box.resizedWidth * box.resizedHeight
        if (pixels.size < size) pixels = IntArray(size)
        image.scale(part, box.resizedWidth, box.resizedHeight, pixels)
        write(pixels, part)
    }

    /** [resized] is [part] scaled to its letterbox. */
    fun write(resized: IntArray, part: LeafTile) {
        tile = part
        box = DetectorMath.letterbox(part.width, part.height, config.inputSize)
        bytes = input.write(resized, box)
    }
}

/** What one update sends to the detector: the whole image, and sometimes one part of it. */
internal class DetectorBatch {
    private var whole: DetectorTensor? = null
    private var part: DetectorTensor? = null
    private var image: LiveImage? = null
    var config: DetectorConfig? = null
        private set
    var tiles = LeafTiles(1, 1)
        private set
    var partIndex: Int? = null
        private set

    /** What to run, the whole image first. */
    val tensors: List<DetectorTensor>
        get() = listOfNotNull(whole, part.takeIf { partIndex != null })

    fun fill(config: DetectorConfig, image: LiveImage, tiles: LeafTiles, partIndex: Int?) {
        if (this.config !== config) {
            whole = null
            part = null
            this.config = config
        }
        this.image = image
        this.tiles = tiles
        this.partIndex = partIndex
        (whole ?: DetectorTensor(config).also { whole = it }).fill(image, tiles.frame)
        if (partIndex != null) {
            (part ?: DetectorTensor(config).also { part = it }).fill(image, tiles.parts[partIndex])
        }
    }

    /** Another graph took over between filling and running. The image is still the same one. */
    fun refill(config: DetectorConfig) = fill(config, checkNotNull(image), tiles, partIndex)

    /** The image goes back to its owner, the buffers stay. */
    fun clear() {
        image = null
    }
}

/** A full-resolution photo, already scaled for one graph: the whole of it and every part. */
internal class DetectorStill(val config: DetectorConfig, val tiles: LeafTiles, private val pixels: List<IntArray>) {
    val steps get() = pixels.size

    fun write(step: Int, tensor: DetectorTensor) =
        tensor.write(pixels[step], if (step == 0) tiles.frame else tiles.parts[step - 1])

    companion object {
        /** Slow, tens of milliseconds for each part. Not for the threads of the video. */
        fun of(image: LiveImage, config: DetectorConfig): DetectorStill {
            val tiles = LeafTiles(image.width, image.height)
            val pixels = (listOf(tiles.frame) + tiles.parts).map { part ->
                val box = DetectorMath.letterbox(part.width, part.height, config.inputSize)
                IntArray(box.resizedWidth * box.resizedHeight).also {
                    image.scale(part, box.resizedWidth, box.resizedHeight, it)
                }
            }
            return DetectorStill(config, tiles, pixels)
        }
    }
}

internal class DetectorTiming {
    val prepareSamples = TimingSamples()
    val inferenceSamples = TimingSamples()
    val decodeSamples = TimingSamples()

    /** Complete detector calls, of both kinds and apart. */
    val frameSamples = TimingSamples()
    val wholeSamples = TimingSamples()
    val tiledSamples = TimingSamples()

    /** The last few runs, for planning the next update. */
    val run = RecentMean()
}

/**
 * Optional LiteRT detector. Any graph/sidecar mismatch returns no detector. It is opened, run and
 * closed on one thread. The properties may be read from any thread.
 */
internal class LeafDetector(
    private val selection: DetectorSelection,
    /** The verified files behind the open graphs. The same files need not be opened twice. */
    val source: Set<String> = emptySet(),
) {
    @Volatile
    var timing = DetectorTiming()
        private set
    val config get() = selection.graph.config
    val inputSize get() = config.inputSize
    val modelVersion get() = selection.graph.bundle.version
    val delegate get() = selection.target.name.lowercase()
    val fallbackReason get() = selection.fallbackReason
    private val usable get() = selection.usable
    private val nms = DetectorMath.RegionNms()

    /** Kept between the steps of one still only. It is five megabytes. */
    private var stillTensor: DetectorTensor? = null

    /** The report counts one pass. The open graph is worth keeping for the next one. */
    fun startPass() {
        timing = DetectorTiming()
    }

    fun detect(batch: DetectorBatch): List<LeafDetection> {
        val timing = timing
        val start = SystemClock.elapsedRealtimeNanos()
        val leaves = selection.detect { graph, runner ->
            if (batch.config !== graph.config) batch.refill(graph.config)
            val found = batch.tensors.map { TileLeaves(it.tile, run(it, graph, runner)) }
            batch.tiles.merge(found.first().leaves, found.drop(1), graph.config.nmsIouThreshold)
        }
        // A failed GPU attempt and the whole-frame CPU retry are one update.
        val spent = SystemClock.elapsedRealtimeNanos() - start
        timing.frameSamples.addNanos(spent)
        (if (batch.partIndex == null) timing.wholeSamples else timing.tiledSamples).addNanos(spent)
        return leaves
    }

    /** One photo of any size, for the result page. */
    fun detect(photo: Bitmap): List<LeafDetection> {
        val image = StillImage(photo, 0)
        val batch = DetectorBatch()
        batch.fill(config, image, LeafTiles(image.width, image.height), null)
        return detect(batch)
    }

    /** One step of a still. Null when the graph changed since the still was scaled. */
    fun detect(still: DetectorStill, step: Int): TileLeaves? = selection.detect { graph, runner ->
        val tensor = when {
            still.config !== graph.config -> null
            step == 0 -> DetectorTensor(graph.config)
            else -> stillTensor
        }
        stillTensor = tensor.takeIf { step < still.steps - 1 }
        tensor?.let {
            still.write(step, it)
            TileLeaves(it.tile, run(it, graph, runner))
        }
    }

    private fun run(tensor: DetectorTensor, graph: DetectorGraph, runner: DetectorRunner): List<LeafDetection> {
        val start = SystemClock.elapsedRealtimeNanos()
        val values = runner.run(tensor.bytes)
        val ran = SystemClock.elapsedRealtimeNanos()
        timing.inferenceSamples.addNanos(ran - start)
        timing.run.add((ran - start) / 1e6f)
        // The scratch list expires with the next region.
        val leaves = nms.run(values, tensor.box, graph.config).toList()
        timing.decodeSamples.addNanos(SystemClock.elapsedRealtimeNanos() - ran)
        return leaves
    }

    fun close() = selection.close()

    companion object {
        private const val TAG = "LeafDetector"

        /**
         * Opens the best graph this phone runs fast enough. [sizes] passed the manifest check of this
         * scan. [earlier] is the detector of the last pass, returned as it is when its files are still
         * the verified ones and closed otherwise.
         */
        fun create(context: Context, sizes: Set<Int>, earlier: LeafDetector? = null): LeafDetector? {
            val small = if (320 in sizes) load(context, 320) else null
            val large = if (640 in sizes) load(context, 640) else null
            // Two graphs that do not belong together cannot replace each other within a pass.
            val pair = listOfNotNull(small, large?.takeIf { small == null || small.matches(it) })
            val source = pair.mapTo(mutableSetOf<String>()) { "${it.config.inputSize}:${it.bundle.bundleSha256}" }
            if (earlier != null) {
                if (earlier.usable && earlier.source == source) return earlier.also { it.startPass() }
                earlier.close()
            }
            if (pair.isEmpty()) return null
            return open(context, small, pair.firstOrNull { it.config.inputSize == 640 }, true, source)
        }

        /** For a single photo. Getting the GPU ready would take longer than the run on the CPU. */
        fun create(context: Context, inputSize: Int): LeafDetector? =
            load(context, inputSize)?.let { open(context, it, null, false, emptySet()) }

        private fun open(
            context: Context,
            small: DetectorGraph?,
            large: DetectorGraph?,
            gpu: Boolean,
            source: Set<String>,
        ): LeafDetector? {
            val prefs = context.getSharedPreferences("live_accelerators", Context.MODE_PRIVATE)
            val selection = DetectorSelection(prefs, small, large, gpu) { graph, target ->
                DetectorRuntime.open(context, graph, target)
            }
            return if (selection.advance()) LeafDetector(selection, source) else null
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
