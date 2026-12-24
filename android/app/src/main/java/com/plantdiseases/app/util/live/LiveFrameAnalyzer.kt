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

/** Keep tile-only leaves inside the association window, with at least two quick GPU updates per sweep. */
internal class TileCadence {
    private var lastSweep: Long? = null
    private var quickFrames = 0

    fun next(now: Long, cpu: Boolean, thermalHeadroom: Float? = null): Boolean {
        val last = lastSweep
        val base = when {
            cpu -> 1
            last != null && now - last >= 700L -> 2
            else -> 4
        }
        val interval = if (thermalHeadroom != null && thermalHeadroom >= FramePace.HOT) base * 2 else base
        if (last == null || quickFrames >= interval) {
            lastSweep = now
            quickFrames = 0
            return true
        }
        quickFrames++
        return false
    }
}

/**
 * Coordinates, votes and leaf photos of one update always come from the same upright camera image.
 * [trackTemperature] comes from the live manifest.
 */
internal class LiveFrameAnalyzer(
    private val detector: LeafDetector,
    private val aqua: AquaClassifier?,
    trackTemperature: Float,
) {
    private var observed: Bitmap? = null
    private val pass = LivePass(trackTemperature) { box -> observed?.let { encodeLeaf(it, box) } }
    private val pace = HintPace()
    private val buffer = ByteArrayOutputStream()
    private val qualities = intArrayOf(90, 75)
    private val gray = IntArray(BlurGate.DOWNSCALE_MAX_SIDE * BlurGate.DOWNSCALE_MAX_SIDE)
    private val tiles = IntArray(72)
    private val counts = IntArray(72)
    private val source = Rect()
    private val destination = Rect()
    private val canvas = Canvas()
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private var scratch: Bitmap? = null
    private var detectorNs = 0L
    private var detectorCalls = 0
    private val cadence = TileCadence()
    private var tiledNs = 0L
    private var tiledCalls = 0
    private var cropChecks = 0
    private var smallCrops = 0
    private var aquaNs = 0L
    private var aquaCalls = 0
    private val cropTiming = TimingSamples()
    private val aquaTiming = TimingSamples()
    private val aquaFrameTiming = TimingSamples()
    private val jpegTiming = TimingSamples()

    val hasAqua get() = aqua != null

    fun lock(id: Int?) = pass.lock(id)

    /** Tell the pass that the camera picture grew by [ratio] around its centre. */
    fun rescale(ratio: Float) = pass.rescale(ratio)

    /** Leaves of one frame for the automatic anchor. Nothing of it enters the pass. */
    fun locate(image: Bitmap, pixels: IntArray? = null): List<Box> =
        detector.detect(image, pixels).filter { it.score >= LeafTracker.START_SCORE }.map { it.box }

    fun analyze(
        image: Bitmap,
        timestampMs: Long,
        pose: LeafPose? = null,
        depth: ArDepthSnapshot? = null,
        pixels: IntArray? = null,
        thermalHeadroom: Float? = null,
    ): LiveFrame {
        val tiled = cadence.next(timestampMs, detector.delegate == "cpu", thermalHeadroom)
        val begin = SystemClock.elapsedRealtimeNanos()
        val detections = detector.detect(image, pixels, tiled)
        val elapsed = SystemClock.elapsedRealtimeNanos() - begin
        if (tiled) {
            tiledNs += elapsed
            tiledCalls++
        }
        detectorNs += elapsed
        detectorCalls++
        val aquaBefore = aquaNs
        observed = image
        pass.inspections = if (detector.delegate == "cpu") LiveTuning.INSPECTIONS else LiveTuning.INSPECTIONS_FAST
        val frame = try {
            pass.observe(detections, timestampMs, depth, pose?.cameraSector, { track ->
                val relative = track.world?.let { depth?.relativePose(it) } ?: pose
                inspect(image, pixels, track.box, relative)
            }, { encodeFrame(image) })
        } finally {
            observed = null
        }
        if (aquaNs != aquaBefore) aquaFrameTiming.addNanos(aquaNs - aquaBefore)
        return frame.copy(hint = pace.next(frame.hint, timestampMs))
    }

    fun finish(metrics: LiveSessionReport, reason: EndReason): LiveReview = pass.finish(snapshot(metrics), reason)

    fun snapshot(metrics: LiveSessionReport): LiveSessionReport =
        pass.snapshot(metrics).copy(
            modelVersion = detector.modelVersion,
            inputSize = detector.inputSize,
            delegate = detector.delegate,
            detectorMs = if (detectorCalls > 0) detectorNs / 1e6 / detectorCalls else null,
            detectorFrames = detectorCalls,
            tiledFrames = tiledCalls,
            tiledMs = if (tiledCalls > 0) tiledNs / 1e6 / tiledCalls else null,
            fullOnlyMs = if (detectorCalls > tiledCalls) (detectorNs - tiledNs) / 1e6 / (detectorCalls - tiledCalls) else null,
            prepareMs = if (detectorCalls > 0) detector.timing.prepareNs / 1e6 / detectorCalls else null,
            runnerMs = if (detectorCalls > 0) detector.timing.runnerNs / 1e6 / detectorCalls else null,
            cropChecks = cropChecks,
            smallCrops = smallCrops,
            aquaCalls = aquaCalls,
            aquaMs = if (aquaCalls > 0) aquaNs / 1e6 / aquaCalls else null,
            detectInferenceMeanMs = detector.timing.inferenceSamples.aggregate().meanMs,
            detectInferenceP90Ms = detector.timing.inferenceSamples.aggregate().p90Ms,
            detectFrameMeanMs = detector.timing.frameSamples.aggregate().meanMs,
            detectFrameP90Ms = detector.timing.frameSamples.aggregate().p90Ms,
            decodeNmsMeanMs = detector.timing.decodeSamples.aggregate().meanMs,
            decodeNmsP90Ms = detector.timing.decodeSamples.aggregate().p90Ms,
            trackerMeanMs = pass.trackerTiming.aggregate().meanMs,
            trackerP90Ms = pass.trackerTiming.aggregate().p90Ms,
            aquaCropMeanMs = cropTiming.aggregate().meanMs,
            aquaCropP90Ms = cropTiming.aggregate().p90Ms,
            aquaInferenceMeanMs = aquaTiming.aggregate().meanMs,
            aquaInferenceP90Ms = aquaTiming.aggregate().p90Ms,
            aquaFrameMeanMs = aquaFrameTiming.aggregate().meanMs,
            aquaFrameP90Ms = aquaFrameTiming.aggregate().p90Ms,
            jpegMeanMs = jpegTiming.aggregate().meanMs,
            jpegP90Ms = jpegTiming.aggregate().p90Ms,
            detectorAccelerator = detector.delegate,
            aquaAccelerator = if (aqua != null) "cpu-xnnpack" else null,
            fallbackReason = detector.fallbackReason,
        )

    private fun inspect(frame: Bitmap, upright: IntArray?, box: Box, pose: LeafPose?): LeafObservation {
        val cropStart = SystemClock.elapsedRealtimeNanos()
        val left = (box.left * frame.width).toInt().coerceIn(0, frame.width - 1)
        val top = (box.top * frame.height).toInt().coerceIn(0, frame.height - 1)
        val width = ceil(box.right * frame.width).toInt().coerceIn(left + 1, frame.width) - left
        val height = ceil(box.bottom * frame.height).toInt().coerceIn(top + 1, frame.height) - top
        val view = QualityView.of(width, height) { y, into ->
            if (upright == null) {
                frame.getPixels(into, 0, width, left, top + y, width, 1)
            } else {
                System.arraycopy(upright, (top + y) * frame.width + left, into, 0, width)
            }
        }
        val quality = Quality(minOf(width, height), variance(view.pixels, view.width, view.height, gray), view.exposure)
        cropChecks++
        if (quality.tooSmall) smallCrops++
        if (!quality.usable || aqua == null) {
            cropTiming.addNanos(SystemClock.elapsedRealtimeNanos() - cropStart)
            return LeafObservation(quality, pose = pose)
        }

        // Only materialize a native-size crop after passing quality. Aqua consumes it synchronously,
        // so the vote, the box and the stored photo always describe the same camera frame.
        source.set(left, top, left + width, top + height)
        val crop = render(frame, maxOf(width, height))
        cropTiming.addNanos(SystemClock.elapsedRealtimeNanos() - cropStart)
        val begin = SystemClock.elapsedRealtimeNanos()
        val prediction = aqua.classify(crop)
        val inference = SystemClock.elapsedRealtimeNanos() - begin
        aquaNs += inference
        aquaCalls++
        aquaTiming.addNanos(inference)
        return LeafObservation(
            quality,
            prediction.probabilities,
            prediction.outOfDistribution,
            if (view.width >= 9 && view.height >= 8) differenceHash(view.pixels, view.width, view.height, tiles, counts) else null,
            pose,
        )
    }

    private fun encodeFrame(image: Bitmap): ByteArray? {
        val start = SystemClock.elapsedRealtimeNanos()
        source.set(0, 0, image.width, image.height)
        return compress(render(image, LiveTuning.PHOTO_MAX_SIDE), start)
    }

    /**
     * One leaf from the full-resolution camera image, with a narrow margin. The server votes over
     * everything in a photo, so a wide frame could not be tied to a single leaf.
     */
    private fun encodeLeaf(image: Bitmap, box: Box): LeafPhoto? {
        val start = SystemClock.elapsedRealtimeNanos()
        val area = leafCrop(box, image.width, image.height)
        source.set(area.left, area.top, area.right, area.bottom)
        val scaled = render(image, LiveTuning.PHOTO_MAX_SIDE)
        val jpeg = compress(scaled, start) ?: return null
        return LeafPhoto(jpeg, area.target, scaled.width, scaled.height)
    }

    private fun compress(scaled: Bitmap, start: Long): ByteArray? {
        for (quality in qualities) {
            buffer.reset()
            if (scaled.compress(Bitmap.CompressFormat.JPEG, quality, buffer) && buffer.size() in 1..UploadGuard.MAX_BYTES) {
                jpegTiming.addNanos(SystemClock.elapsedRealtimeNanos() - start)
                return buffer.toByteArray()
            }
        }
        jpegTiming.addNanos(SystemClock.elapsedRealtimeNanos() - start)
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
        private const val LEAF_MARGIN = 0.10f

        /** Pixels to cut out around a leaf, and the leaf's normalized box inside them. */
        internal class LeafCrop(val left: Int, val top: Int, val right: Int, val bottom: Int, val target: Box)

        internal fun leafCrop(box: Box, width: Int, height: Int): LeafCrop {
            val marginX = box.width * LEAF_MARGIN
            val marginY = box.height * LEAF_MARGIN
            val left = ((box.left - marginX) * width).toInt().coerceIn(0, width - 1)
            val top = ((box.top - marginY) * height).toInt().coerceIn(0, height - 1)
            val right = ceil((box.right + marginX) * width).toInt().coerceIn(left + 1, width)
            val bottom = ceil((box.bottom + marginY) * height).toInt().coerceIn(top + 1, height)
            val target = Box(
                ((box.left * width - left) / (right - left)).coerceIn(0f, 1f),
                ((box.top * height - top) / (bottom - top)).coerceIn(0f, 1f),
                ((box.right * width - left) / (right - left)).coerceIn(0f, 1f),
                ((box.bottom * height - top) / (bottom - top)).coerceIn(0f, 1f),
            )
            return LeafCrop(left, top, right, bottom, target)
        }

        internal fun luma(pixel: Int): Int =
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
