package com.plantdiseases.app.util.live

import android.graphics.Bitmap
import android.os.SystemClock
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.BlurGate
import java.io.ByteArrayOutputStream
import kotlin.math.ceil
import kotlin.math.roundToInt

/** Coordinates, votes and confirmation JPEGs always refer to the same upright camera image. */
internal class LiveFrameAnalyzer(private val detector: LeafDetector, private val aqua: AquaClassifier?) {
    private val pass = LivePass()
    private var detectorNs = 0L
    private var detectorCalls = 0
    private var aquaNs = 0L
    private var aquaCalls = 0

    val hasAqua get() = aqua != null

    fun analyze(
        image: Bitmap,
        timestampMs: Long,
        pose: LeafPose? = null,
        depth: ArDepthSnapshot? = null,
    ): LiveFrame {
        val begin = SystemClock.elapsedRealtimeNanos()
        val detections = detector.detect(image)
        detectorNs += SystemClock.elapsedRealtimeNanos() - begin
        detectorCalls++
        return pass.observe(detections, timestampMs, depth, { track ->
            val relative = track.world?.let { depth?.relativePose(it) } ?: pose
            inspect(image, track.box).copy(pose = relative)
        }, { encodeFrame(image) })
    }

    fun finish(metrics: LiveSessionReport): LiveReview = pass.finish(snapshot(metrics))

    fun snapshot(metrics: LiveSessionReport): LiveSessionReport =
        metrics.copy(
            modelVersion = detector.modelVersion,
            inputSize = detector.inputSize,
            delegate = "cpu",
            detectorMs = if (detectorCalls > 0) detectorNs / 1e6 / detectorCalls else null,
            aquaMs = if (aquaCalls > 0) aquaNs / 1e6 / aquaCalls else null,
        )

    private fun inspect(frame: Bitmap, box: Box): LeafObservation {
        val left = (box.left * frame.width).toInt().coerceIn(0, frame.width - 1)
        val top = (box.top * frame.height).toInt().coerceIn(0, frame.height - 1)
        val width = ceil(box.right * frame.width).toInt().coerceIn(left + 1, frame.width) - left
        val height = ceil(box.bottom * frame.height).toInt().coerceIn(top + 1, frame.height) - top
        val crop = Bitmap.createBitmap(frame, left, top, width, height)
        try {
            val small = limitSize(crop, BlurGate.DOWNSCALE_MAX_SIDE)
            val w = small.width
            val h = small.height
            val pixels = IntArray(w * h)
            small.getPixels(pixels, 0, w, 0, 0, w, h)
            if (small !== crop) small.recycle()
            val quality = Quality(
                minOf(width, height),
                BlurGate.laplacianVariance(pixels, w, h),
                pixels.sumOf { luma(it) } / (255f * pixels.size),
            )
            if (!quality.usable || aqua == null) return LeafObservation(quality)
            val begin = SystemClock.elapsedRealtimeNanos()
            val prediction = aqua.classify(crop)
            aquaNs += SystemClock.elapsedRealtimeNanos() - begin
            aquaCalls++
            return LeafObservation(
                quality,
                prediction.probabilities,
                prediction.outOfDistribution,
                if (w >= 9 && h >= 8) differenceHash(pixels, w, h) else null,
            )
        } finally {
            // createBitmap may return the input for a full-frame leaf.
            if (crop !== frame) crop.recycle()
        }
    }

    private fun encodeFrame(image: Bitmap): ByteArray? {
        val scaled = limitSize(image, 1024)
        return try {
            val buffer = ByteArrayOutputStream()
            for (quality in intArrayOf(90, 75)) {
                buffer.reset()
                if (scaled.compress(Bitmap.CompressFormat.JPEG, quality, buffer) && buffer.size() in 1..1_048_576) {
                    return buffer.toByteArray()
                }
            }
            null
        } finally {
            if (scaled !== image) scaled.recycle()
        }
    }

    private fun limitSize(image: Bitmap, limit: Int): Bitmap {
        val longest = maxOf(image.width, image.height)
        if (longest <= limit) return image
        val ratio = limit.toFloat() / longest
        return Bitmap.createScaledBitmap(
            image,
            (image.width * ratio).roundToInt().coerceAtLeast(1),
            (image.height * ratio).roundToInt().coerceAtLeast(1),
            true,
        )
    }

    companion object {
        private fun luma(pixel: Int): Int =
            (77 * (pixel shr 16 and 255) + 150 * (pixel shr 8 and 255) + 29 * (pixel and 255)) shr 8

        /** Average 9 x 8 tiles before comparing neighbours so pixel noise cannot cast extra votes. */
        internal fun differenceHash(pixels: IntArray, width: Int, height: Int): Long {
            require(width >= 9 && height >= 8 && pixels.size == width * height)
            val tiles = IntArray(72)
            val counts = IntArray(72)
            for (y in 0 until height) {
                val row = y * 8 / height * 9
                for (x in 0 until width) {
                    val tile = row + x * 9 / width
                    tiles[tile] += luma(pixels[y * width + x])
                    counts[tile]++
                }
            }
            var hash = 0L
            for (i in 0 until 64) {
                val left = i + i / 8
                if (tiles[left] / counts[left] > tiles[left + 1] / counts[left + 1]) {
                    hash = hash or (1L shl i)
                }
            }
            return hash
        }
    }
}
