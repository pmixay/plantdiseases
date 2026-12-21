package com.plantdiseases.app.util.live

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.os.SystemClock
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.BlurGate
import java.io.ByteArrayOutputStream
import kotlin.math.ceil
import kotlin.math.roundToInt

/** Coordinates, votes and confirmation JPEGs always refer to the same upright camera image. */
internal class LiveFrameAnalyzer(private val detector: LeafDetector, private val aqua: AquaClassifier?) {
    private val pass = LivePass()
    private val buffer = ByteArrayOutputStream()
    private val qualities = intArrayOf(90, 75)
    private val limit = BlurGate.DOWNSCALE_MAX_SIDE
    private val pixels = IntArray(limit * limit)
    private val gray = IntArray(limit * limit)
    private val tiles = IntArray(72)
    private val counts = IntArray(72)
    private val source = Rect()
    private val destination = Rect()
    private val canvas = Canvas()
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private var scratch: Bitmap? = null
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
        pixels: IntArray? = null,
    ): LiveFrame {
        val begin = SystemClock.elapsedRealtimeNanos()
        val detections = detector.detect(image, pixels)
        detectorNs += SystemClock.elapsedRealtimeNanos() - begin
        detectorCalls++
        return pass.observe(detections, timestampMs, depth, pose?.cameraSector, { track ->
            val relative = track.world?.let { depth?.relativePose(it) } ?: pose
            inspect(image, track.box).copy(pose = relative)
        }, { encodeFrame(image) })
    }

    fun finish(metrics: LiveSessionReport): LiveReview = pass.finish(snapshot(metrics))

    fun snapshot(metrics: LiveSessionReport): LiveSessionReport =
        metrics.copy(
            modelVersion = detector.modelVersion,
            inputSize = detector.inputSize,
            delegate = detector.delegate,
            detectorMs = if (detectorCalls > 0) detectorNs / 1e6 / detectorCalls else null,
            aquaMs = if (aquaCalls > 0) aquaNs / 1e6 / aquaCalls else null,
        )

    private fun inspect(frame: Bitmap, box: Box): LeafObservation {
        val left = (box.left * frame.width).toInt().coerceIn(0, frame.width - 1)
        val top = (box.top * frame.height).toInt().coerceIn(0, frame.height - 1)
        val width = ceil(box.right * frame.width).toInt().coerceIn(left + 1, frame.width) - left
        val height = ceil(box.bottom * frame.height).toInt().coerceIn(top + 1, frame.height) - top
        source.set(left, top, left + width, top + height)
        val small = render(frame, limit)
        val w = small.width
        val h = small.height
        small.getPixels(pixels, 0, w, 0, 0, w, h)
        var exposure = 0
        for (i in 0 until w * h) exposure += luma(pixels[i])
        val quality = Quality(
            minOf(width, height),
            variance(pixels, w, h, gray),
            exposure / (255f * (w * h)),
        )
        if (!quality.usable || aqua == null) return LeafObservation(quality)

        // Only materialize a native-size crop after passing quality. Aqua consumes it synchronously.
        val crop = if (w == width && h == height) small else render(frame, maxOf(width, height))
        val begin = SystemClock.elapsedRealtimeNanos()
        val prediction = aqua.classify(crop)
        aquaNs += SystemClock.elapsedRealtimeNanos() - begin
        aquaCalls++
        return LeafObservation(
            quality,
            prediction.probabilities,
            prediction.outOfDistribution,
            if (w >= 9 && h >= 8) differenceHash(pixels, w, h, tiles, counts) else null,
        )
    }

    private fun encodeFrame(image: Bitmap): ByteArray? {
        source.set(0, 0, image.width, image.height)
        val scaled = render(image, 1024)
        for (quality in qualities) {
            buffer.reset()
            if (scaled.compress(Bitmap.CompressFormat.JPEG, quality, buffer) && buffer.size() in 1..1_048_576) {
                return buffer.toByteArray()
            }
        }
        return null
    }

    /** Worker-only bitmap. Neither a view nor the evidence ledger retains it. */
    private fun render(frame: Bitmap, maxSide: Int): Bitmap {
        val scale = minOf(1f, maxSide.toFloat() / maxOf(source.width(), source.height()))
        val width = (source.width() * scale).roundToInt().coerceAtLeast(1)
        val height = (source.height() * scale).roundToInt().coerceAtLeast(1)
        if (width == frame.width && height == frame.height) return frame
        val old = scratch
        val out = if (old == null || old.allocationByteCount < width * height * 4) {
            old?.recycle()
            Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { scratch = it }
        } else {
            old.reconfigure(width, height, Bitmap.Config.ARGB_8888)
            old
        }
        destination.set(0, 0, width, height)
        canvas.setBitmap(out)
        canvas.drawBitmap(frame, source, destination, paint)
        canvas.setBitmap(null)
        return out
    }

    companion object {
        private fun luma(pixel: Int): Int =
            (77 * (pixel shr 16 and 255) + 150 * (pixel shr 8 and 255) + 29 * (pixel and 255)) shr 8

        /** BlurGate.laplacianVariance with caller-owned gray storage. Tested against that implementation. */
        internal fun variance(pixels: IntArray, width: Int, height: Int, gray: IntArray): Double {
            if (width < 3 || height < 3) return 0.0
            for (i in 0 until width * height) {
                val pixel = pixels[i]
                val red = pixel shr 16 and 255
                val green = pixel shr 8 and 255
                gray[i] = (red * 19595 + green * 38470 + (pixel and 255) * 7471 + 32768) shr 16
            }
            var sum = 0.0
            var squares = 0.0
            for (y in 1 until height - 1) {
                for (x in 1 until width - 1) {
                    val i = y * width + x
                    val lap = gray[i - width] + gray[i + width] + gray[i - 1] + gray[i + 1] - 4 * gray[i]
                    sum += lap
                    squares += lap.toDouble() * lap
                }
            }
            val count = (width - 2) * (height - 2)
            val mean = sum / count
            return squares / count - mean * mean
        }

        /** Average 9 x 8 tiles before comparing neighbours so pixel noise cannot cast extra votes. */
        internal fun differenceHash(
            pixels: IntArray,
            width: Int,
            height: Int,
            tiles: IntArray = IntArray(72),
            counts: IntArray = IntArray(72),
        ): Long {
            require(width >= 9 && height >= 8 && pixels.size >= width * height)
            tiles.fill(0)
            counts.fill(0)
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
