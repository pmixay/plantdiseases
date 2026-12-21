package com.plantdiseases.app.util.live

import android.graphics.Bitmap
import android.util.Log
import com.plantdiseases.app.util.PilResize
import org.json.JSONObject
import org.tensorflow.lite.DataType
import org.tensorflow.lite.Interpreter
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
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

    internal fun nms(
        detections: List<LeafDetection>,
        iouThreshold: Float,
        maxDetections: Int,
    ): List<LeafDetection> {
        require(iouThreshold in 0f..1f && maxDetections > 0)
        val keep = ArrayList<LeafDetection>(min(maxDetections, detections.size))
        for (candidate in detections.sortedByDescending { it.score }) {
            if (keep.none { iou(it.box, candidate.box) > iouThreshold }) {
                keep += candidate
                if (keep.size == maxDetections) break
            }
        }
        return keep
    }

    /** Decode contiguous [cx, cy, width, height, score] rows from the graph. */
    internal fun decode(
        values: FloatArray,
        letterbox: DetectorLetterbox,
        scoreThreshold: Float,
    ): List<LeafDetection> {
        require(values.size % 5 == 0)
        val accepted = ArrayList<LeafDetection>()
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
    private val normalized = Array(3) { channel ->
        FloatArray(256) { (it / 255f - config.mean[channel]) / config.std[channel] }
    }

    fun write(resized: IntArray, box: DetectorLetterbox): ByteBuffer {
        require(box.inputSize == size && resized.size == box.resizedWidth * box.resizedHeight)
        buffer.clear()
        var index = 0
        for (row in 0 until size) {
            val inside = row - box.padTop in 0 until box.resizedHeight
            for (column in 0 until size) {
                val pixel = if (inside && column - box.padLeft in 0 until box.resizedWidth) {
                    resized[index++]
                } else {
                    0x727272 // PIL letterbox uses grey 114.
                }
                buffer.putFloat(normalized[0][pixel shr 16 and 255])
                buffer.putFloat(normalized[1][pixel shr 8 and 255])
                buffer.putFloat(normalized[2][pixel and 255])
            }
        }
        buffer.rewind()
        return buffer
    }
}

/** Optional LiteRT detector. Any graph/sidecar mismatch returns no detector. */
class LeafDetector private constructor(
    private val interpreter: Interpreter,
    private val config: DetectorConfig,
    val modelVersion: String,
) {
    val inputSize get() = config.inputSize
    private var closed = false
    private val input = DetectorInput(config)
    private val output = ByteBuffer.allocateDirect(interpreter.getOutputTensor(0).numBytes())
        .order(ByteOrder.nativeOrder())

    @Synchronized
    fun detect(bitmap: Bitmap): List<LeafDetection> {
        if (closed || bitmap.width <= 0 || bitmap.height <= 0) return emptyList()
        val box = DetectorMath.letterbox(bitmap.width, bitmap.height, config.inputSize)
        val resized = PilResize.resize(
            bitmap.width,
            bitmap.height,
            box.resizedWidth,
            box.resizedHeight,
        ) { y, row -> bitmap.getPixels(row, 0, bitmap.width, 0, y, bitmap.width, 1) }
        output.clear()
        interpreter.run(input.write(resized, box), output)
        output.rewind()

        // The verified graph contract is a contiguous [1,N,5] row tensor.
        val values = FloatArray(output.remaining() / Float.SIZE_BYTES) { output.float }
        val accepted = DetectorMath.decode(values, box, config.scoreThreshold)
        return DetectorMath.nms(accepted, config.nmsIouThreshold, config.maxDetections)
    }

    @Synchronized
    fun close() {
        if (!closed) {
            closed = true
            interpreter.close()
        }
    }

    companion object {
        private const val TAG = "LeafDetector"

        fun create(context: android.content.Context, inputSize: Int = 320): LeafDetector? {
            val bundle = LiveModelManager.verifiedBundle(context, inputSize) ?: return null
            return try {
                val sidecar = JSONObject(bundle.classesFile.readText())
                val config = parseConfig(sidecar, inputSize)
                val interpreter = Interpreter(
                    loadModel(bundle.modelFile),
                    Interpreter.Options().apply { setNumThreads(2) },
                )
                try {
                    validateContract(interpreter, inputSize)
                    LeafDetector(interpreter, config, bundle.version)
                } catch (error: Exception) {
                    interpreter.close()
                    throw error
                }
            } catch (error: Exception) {
                Log.w(TAG, "Live detector unavailable", error)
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

        private fun validateContract(interpreter: Interpreter, inputSize: Int) {
            require(interpreter.inputTensorCount == 1 && interpreter.outputTensorCount == 1)
            val input = interpreter.getInputTensor(0)
            require(input.dataType() == DataType.FLOAT32)
            require(input.shape().contentEquals(intArrayOf(1, inputSize, inputSize, 3)))
            val output = interpreter.getOutputTensor(0)
            require(output.dataType() == DataType.FLOAT32)
            val shape = output.shape()
            require(outputShapeMatches(shape, inputSize))
        }

        private fun loadModel(file: java.io.File): MappedByteBuffer =
            RandomAccessFile(file, "r").use { it.channel.map(FileChannel.MapMode.READ_ONLY, 0, it.length()) }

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
