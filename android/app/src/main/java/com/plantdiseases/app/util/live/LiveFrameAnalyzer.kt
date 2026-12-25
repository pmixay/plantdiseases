package com.plantdiseases.app.util.live

import android.graphics.Bitmap
import android.os.SystemClock
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.BlurGate
import java.io.ByteArrayOutputStream
import kotlin.math.ceil
import kotlin.math.roundToInt

/**
 * What one pass does with an image: finds the leaves, looks at one or two of them closely and takes
 * their photos. Boxes, votes and photos of one update always come from the same image.
 *
 * Everything runs on the CPU thread of the [LivePipeline], except [detect].
 */
internal class LiveFrameAnalyzer(
    private val detector: LeafDetector,
    private val aqua: AquaClassifier?,
    private val motion: CameraMotion,
    private val listener: Listener,
    /** In 2D the camera thread measures the motion of every image. In AR it is done here. */
    private val ar: Boolean = false,
    trackTemperature: Float = 1f,
    /** 2D only. */
    private val tilt: PhoneTilt = PhoneTilt(),
    /** 2D only. */
    private val aim: PhoneAim = PhoneAim(),
    /** See [LivePass]. */
    sides: Int = 1,
    private val headroom: () -> Float? = { null },
) : LivePipeline.Stages {
    interface Listener {
        /** CPU thread. [workNs] is the time that thread needed to prepare and judge one image. */
        fun onUpdate(frame: LiveFrame, still: Boolean, workNs: Long)

        /** CPU thread. A still is done, [used] when its leaves were judged. */
        fun onStill(used: Boolean, askedMs: Long)

        /** Any thread. */
        fun onFailed(error: Throwable)
    }

    /** The image being judged. [toImage] leads from the boxes of the update back to its pixels. */
    private class Subject(val image: LiveImage, private val toImage: FrameShift?) {
        fun place(box: Box) = toImage?.apply(box) ?: box
    }

    private var subject: Subject? = null
    private val pass = LivePass(ar, trackTemperature, sides) { box -> subject?.let { encodeLeaf(it.image, it.place(box)) } }
    private val rule = TileRule()
    private var tiles = LeafTiles(1, 1)
    private var leaves = emptyList<LeafDetection>()
    private var lastMs: Long? = null
    private var preparedNs = 0L

    /** The detector starts a new count when the next pass takes it over. */
    private val timing = detector.timing

    private val buffer = ByteArrayOutputStream()
    private val qualities = intArrayOf(90, 75)
    private val limit = BlurGate.DOWNSCALE_MAX_SIDE
    private val pixels = IntArray(limit * limit)
    private val gray = IntArray(limit * limit)
    private val blocks = IntArray(72)
    private val counts = IntArray(72)
    private var photo = IntArray(0)
    private var scratch: Bitmap? = null

    private var cropChecks = 0
    private var smallCrops = 0
    private var aquaNs = 0L
    private val cropTiming = TimingSamples()
    private val aquaTiming = TimingSamples()
    private val aquaFrameTiming = TimingSamples()
    private val jpegTiming = TimingSamples()
    private val judgeTiming = TimingSamples()

    val hasAqua get() = aqua != null

    /** What a still has to be scaled for. Any thread. */
    val config get() = detector.config

    fun lock(id: Int?) = pass.lock(id)

    override fun prepare(frame: CameraFrame, batch: DetectorBatch) {
        val start = SystemClock.elapsedRealtimeNanos()
        if (ar) {
            motion.track(
                frame.luma,
                left = 0,
                top = 0,
                width = frame.sensorWidth,
                height = frame.sensorHeight,
                rotation = frame.rotation,
                timestampMs = frame.timestampMs,
            )
        }
        if (tiles.frame.width != frame.width || tiles.frame.height != frame.height) {
            tiles = LeafTiles(frame.width, frame.height)
        }
        val slow = timing.run.value > SLOW_RUN_MS
        batch.fill(detector.config, frame, tiles, rule.next(tiles, leaves, headroom(), slow))
        preparedNs = SystemClock.elapsedRealtimeNanos() - start
        timing.prepareSamples.addNanos(preparedNs)
    }

    override fun detect(batch: DetectorBatch): List<LeafDetection> = detector.detect(batch)

    override fun detect(still: DetectorStill, step: Int): TileLeaves? = detector.detect(still, step)

    override fun judge(update: Detected) {
        leaves = update.leaves
        val now = update.timestampMs
        observe(
            Subject(update.image, null),
            LeafUpdate(
                detections = update.leaves,
                timestampMs = now,
                shift = lastMs?.let { motion.between(it, now) },
                depth = update.view?.depth,
                pose = update.view?.pose,
                circle = update.view?.circle ?: 0,
                upright = tilt.upright(now),
                aspect = aspect(update.image),
                phone = if (ar) null else aim.at(now),
            ),
        )
    }

    /**
     * Video images were judged since the still was taken, so its leaves are moved to where the last
     * of them has them. Without a known move they could be mistaken for other leaves.
     */
    override fun judge(still: LivePipeline.StillJob, parts: List<TileLeaves>?) {
        val last = lastMs
        val shift = if (last == null || parts == null) null else motion.between(still.timestampMs, last)
        try {
            if (last != null && parts != null && shift != null) {
                val found = still.scaled.tiles.merge(parts.first().leaves, parts.drop(1), still.scaled.config.nmsIouThreshold)
                val moved = found.mapNotNull { leaf ->
                    shift.apply(leaf.box).inView(STILL_SHARE)?.let { LeafDetection(it, leaf.score) }
                }
                observe(
                    Subject(still.image, shift.inverse()),
                    LeafUpdate(
                        moved,
                        last + 1,
                        shift = FrameShift(),
                        still = true,
                        upright = tilt.upright(still.timestampMs),
                        aspect = aspect(still.image),
                        // The boxes were moved to that image, so the phone is where it was then.
                        phone = aim.at(last),
                    ),
                )
            }
        } finally {
            still.image.close()
        }
        listener.onStill(shift != null, still.askedMs)
    }

    override fun failed(error: Throwable) = listener.onFailed(error)

    private fun observe(seen: Subject, update: LeafUpdate) {
        val start = SystemClock.elapsedRealtimeNanos()
        val aquaBefore = aquaNs
        subject = seen
        val frame = try {
            pass.observe(
                update,
                inspect = { track -> inspect(seen.image, seen.place(track.box)) },
                encode = { encodeFrame(seen.image) },
            )
        } finally {
            subject = null
        }
        lastMs = update.timestampMs
        if (aquaNs != aquaBefore) aquaFrameTiming.addNanos(aquaNs - aquaBefore)
        val spent = SystemClock.elapsedRealtimeNanos() - start
        if (!update.still) judgeTiming.addNanos(spent)
        listener.onUpdate(frame, update.still, spent + preparedNs)
    }

    fun finish(metrics: LiveSessionReport): LiveReview = pass.finish(snapshot(metrics))

    fun snapshot(metrics: LiveSessionReport): LiveSessionReport {
        val updates = timing.frameSamples.aggregate()
        val inference = timing.inferenceSamples.aggregate()
        val decode = timing.decodeSamples.aggregate()
        val prepare = timing.prepareSamples.aggregate()
        val tiled = timing.tiledSamples.aggregate()
        val tracker = pass.trackerTiming.aggregate()
        val crop = cropTiming.aggregate()
        val classify = aquaTiming.aggregate()
        val classifyFrame = aquaFrameTiming.aggregate()
        val jpeg = jpegTiming.aggregate()
        val judge = judgeTiming.aggregate()
        return pass.snapshot(metrics).copy(
            modelVersion = detector.modelVersion,
            inputSize = detector.inputSize,
            delegate = detector.delegate,
            // One update from the camera image to the boxes, without the time between its steps.
            meanAnalysisMs = listOfNotNull(prepare.meanMs, updates.meanMs, judge.meanMs).sum(),
            detectorMs = updates.meanMs,
            detectorFrames = updates.count,
            tiledFrames = tiled.count,
            tiledMs = tiled.meanMs,
            fullOnlyMs = timing.wholeSamples.aggregate().meanMs,
            prepareMs = prepare.meanMs,
            prepareP90Ms = prepare.p90Ms,
            runnerMs = inference.meanMs?.let { it * inference.count / updates.count.coerceAtLeast(1) },
            cropChecks = cropChecks,
            smallCrops = smallCrops,
            aquaCalls = classify.count,
            aquaMs = classify.meanMs,
            detectInferenceMeanMs = inference.meanMs,
            detectInferenceP90Ms = inference.p90Ms,
            detectFrameMeanMs = updates.meanMs,
            detectFrameP90Ms = updates.p90Ms,
            decodeNmsMeanMs = decode.meanMs,
            decodeNmsP90Ms = decode.p90Ms,
            trackerMeanMs = tracker.meanMs,
            trackerP90Ms = tracker.p90Ms,
            aquaCropMeanMs = crop.meanMs,
            aquaCropP90Ms = crop.p90Ms,
            aquaInferenceMeanMs = classify.meanMs,
            aquaInferenceP90Ms = classify.p90Ms,
            aquaFrameMeanMs = classifyFrame.meanMs,
            aquaFrameP90Ms = classifyFrame.p90Ms,
            jpegMeanMs = jpeg.meanMs,
            jpegP90Ms = jpeg.p90Ms,
            judgeMs = judge.meanMs,
            judgeP90Ms = judge.p90Ms,
            detectorAccelerator = detector.delegate,
            aquaAccelerator = if (aqua != null) "cpu-xnnpack" else null,
            fallbackReason = detector.fallbackReason,
        )
    }

    private fun inspect(image: LiveImage, box: Box): LeafObservation {
        val cropStart = SystemClock.elapsedRealtimeNanos()
        val part = area(box, image.width, image.height)
        // The server shrinks to this size with the same filter before it measures sharpness.
        val scale = minOf(1f, limit.toFloat() / maxOf(part.width, part.height))
        val w = (part.width * scale).roundToInt().coerceAtLeast(1)
        val h = (part.height * scale).roundToInt().coerceAtLeast(1)
        image.scale(part, w, h, pixels)
        var exposure = 0
        for (i in 0 until w * h) exposure += luma(pixels[i])
        val quality = Quality(
            minOf(part.width, part.height),
            variance(pixels, w, h, gray),
            exposure / (255f * (w * h)),
        )
        cropChecks++
        if (quality.tooSmall) smallCrops++
        cropTiming.addNanos(SystemClock.elapsedRealtimeNanos() - cropStart)
        if (!quality.usable || aqua == null) return LeafObservation(quality)

        val begin = SystemClock.elapsedRealtimeNanos()
        val prediction = aqua.classify(part.width, part.height) { width, height, into ->
            image.scale(part, width, height, into)
        }
        val inference = SystemClock.elapsedRealtimeNanos() - begin
        aquaNs += inference
        aquaTiming.addNanos(inference)
        return LeafObservation(
            quality,
            prediction.probabilities,
            prediction.outOfDistribution,
            if (w >= 9 && h >= 8) differenceHash(pixels, w, h, blocks, counts) else null,
        )
    }

    private fun encodeFrame(image: LiveImage): ByteArray? = encode(image, LeafTile(0, 0, image.width, image.height))

    /**
     * One leaf from the full-resolution camera image, with a narrow margin. The server votes over
     * everything in a photo, so a wide frame could not be tied to a single leaf.
     */
    private fun encodeLeaf(image: LiveImage, box: Box): LeafPhoto? {
        val area = leafCrop(box, image.width, image.height)
        val jpeg = encode(image, LeafTile(area.left, area.top, area.right - area.left, area.bottom - area.top)) ?: return null
        val picture = scratch ?: return null
        return LeafPhoto(jpeg, area.target, picture.width, picture.height)
    }

    private fun encode(image: LiveImage, area: LeafTile): ByteArray? {
        val start = SystemClock.elapsedRealtimeNanos()
        val picture = render(image, area)
        var jpeg: ByteArray? = null
        for (quality in qualities) {
            buffer.reset()
            val written = picture.compress(Bitmap.CompressFormat.JPEG, quality, buffer)
            if (written && buffer.size() in 1..LiveCandidates.MAX_PHOTO_BYTES) {
                jpeg = buffer.toByteArray()
                break
            }
        }
        jpegTiming.addNanos(SystemClock.elapsedRealtimeNanos() - start)
        return jpeg
    }

    /** Worker-only bitmap. Neither a view nor the evidence ledger retains it. */
    private fun render(image: LiveImage, area: LeafTile): Bitmap {
        val scale = minOf(1f, LiveCandidates.MAX_PHOTO_SIDE.toFloat() / maxOf(area.width, area.height))
        val width = (area.width * scale).roundToInt().coerceAtLeast(1)
        val height = (area.height * scale).roundToInt().coerceAtLeast(1)
        if (photo.size < width * height) photo = IntArray(width * height)
        image.scale(area, width, height, photo)
        val old = scratch
        val out = if (old == null || old.allocationByteCount < width * height * 4) {
            old?.recycle()
            Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { scratch = it }
        } else {
            old.reconfigure(width, height, Bitmap.Config.ARGB_8888)
            old
        }
        out.setPixels(photo, 0, width, 0, 0, width, height)
        return out
    }

    companion object {
        private const val LEAF_MARGIN = 0.10f

        /** Two runs in one update must leave room for seven updates a second. */
        private const val SLOW_RUN_MS = 75f

        /** A leaf of a still that has since moved out of the view by more than this is left out. */
        private const val STILL_SHARE = 0.9f

        private fun aspect(image: LiveImage) = image.width.toFloat() / image.height

        /** The pixels under a box, whole ones only. */
        private fun area(box: Box, width: Int, height: Int): LeafTile {
            val left = (box.left * width).toInt().coerceIn(0, width - 1)
            val top = (box.top * height).toInt().coerceIn(0, height - 1)
            val right = ceil(box.right * width).toInt().coerceIn(left + 1, width)
            val bottom = ceil(box.bottom * height).toInt().coerceIn(top + 1, height)
            return LeafTile(left, top, right - left, bottom - top)
        }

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
