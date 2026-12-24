package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.os.Debug
import android.os.PerformanceHintManager
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import androidx.camera.core.ImageProxy
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.live.AnchorPoint
import com.plantdiseases.app.util.live.ArAutoAnchor
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.ArScanGuide
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.CpuThreadRule
import com.plantdiseases.app.util.live.EndReason
import com.plantdiseases.app.util.live.Guidance
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafDetector
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveFrameAnalyzer
import com.plantdiseases.app.util.live.LiveFrameGate
import com.plantdiseases.app.util.live.LiveModelManager
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.LiveTuning
import com.plantdiseases.app.util.live.ThermalSampler
import com.plantdiseases.app.util.live.TimingSamples
import com.plantdiseases.app.util.live.UprightRgba

/** The detector graphs of a pass. Both are verified files on the phone. */
internal data class LiveGraphs(val inputSize: Int, val large: Boolean = false)

/** What one analysed camera picture says. */
internal class LiveShot(
    /** Null in AR until the plant has its anchor. */
    val frame: LiveFrame?,
    /** The whole picture is too dark or too bright. */
    val light: Hint?,
    val width: Int,
    val height: Int,
    /** AR only: the picture to draw. Whoever takes the shot owns it. */
    val picture: Bitmap? = null,
    val walk: ArProgress? = null,
)

/**
 * One pass: its interpreters, its evidence and its timing. Every function runs on the camera
 * executor, except [loaded], [watched], [stop] and [ready], which any thread may use.
 */
internal class LiveScanWorker(
    private val context: Context,
    private val graphs: LiveGraphs,
    ar: Boolean,
    private val events: Events,
) {
    interface Events {
        /** Both models are loaded, or this phone cannot run them. */
        fun onReady(usable: Boolean)

        fun onShot(shot: LiveShot)

        /** Only while [watched], or to say why no model runs. */
        fun onSample(report: LiveSessionReport)

        fun onAnchor(point: AnchorPoint)

        /** AR did not find the plant for too long. */
        fun onArLost()

        fun onError()
    }

    /** The models are in memory, or cannot be. */
    @Volatile
    var loaded = false
        private set

    /** The staff panel is open. Reading the memory use costs too much to do it for nobody. */
    @Volatile
    var watched = false

    private val gate = LiveFrameGate()
    private var guide = if (ar) ArScanGuide() else null
    private val anchoring = ArAutoAnchor()
    private var located: List<Box> = emptyList()
    private var locateAt = 0L
    private var lastAr = 0L
    private var arWaitMs = 0L
    private val power = context.getSystemService(PowerManager::class.java)
    private val rgba = UprightRgba()
    private var upright: Bitmap? = null
    private var detector: LeafDetector? = null
    private var aqua: AquaClassifier? = null
    private var processor: LiveFrameAnalyzer? = null
    private var failure: String? = null
    private var started = 0L
    private var last = 0L
    private var lastSample = 0L
    private var count = 0
    private var totalNs = 0L
    private var sectors: Int? = null
    private var peakPssMb: Int? = null
    private var lastMemoryCheck = 0L
    private val convertTiming = TimingSamples()
    private var hintSession: PerformanceHintManager.Session? = null
    private val thermal = ThermalSampler { runCatching { power?.getThermalHeadroom(10) }.getOrNull() }

    fun ready(now: Long) = gate.ready(now)

    fun stop() = gate.stop()

    fun load() {
        // Created on this thread, so that the hint session follows the one doing the work.
        hintSession = runCatching {
            context.getSystemService(PerformanceHintManager::class.java)
                ?.createHintSession(intArrayOf(Process.myTid()), 100_000_000L)
        }.getOrNull()
        val usable = try {
            open()
        } catch (_: Exception) {
            false
        }
        loaded = true
        if (!usable) events.onSample(metrics())
        events.onReady(usable)
    }

    /** Without Aqua no leaf gets a photo and the pass could never end, so both models are needed. */
    private fun open(): Boolean {
        val leaf = LeafDetector.create(context, graphs.inputSize, graphs.large) { failure = it } ?: return false
        detector = leaf
        val classifier = AquaClassifier.create(context) ?: return false
        aqua = classifier
        if (classifier.classNames.toSet() != CANONICAL_ANALYSIS_CLASS_KEYS) return false
        processor = LiveFrameAnalyzer(leaf, classifier, LiveModelManager.trackTemperature(context))
        return true
    }

    fun lock(id: Int?) {
        processor?.lock(id)
    }

    fun rescale(change: Float) {
        processor?.rescale(change)
    }

    /** AR is gone. The pass keeps its photos and goes on with the ordinary camera. */
    fun leaveAr() {
        guide = null
    }

    fun analyze(image: ImageProxy) {
        try {
            val analyzer = processor ?: return
            val now = SystemClock.elapsedRealtime()
            if (image.cropRect.isEmpty || !gate.ready(now)) return
            val headroom = thermal.at(now)
            val begin = SystemClock.elapsedRealtimeNanos()
            val luma = meanLuma(image)
            val pixels = convert(image)
            val bitmap = checkNotNull(upright)
            convertTiming.addNanos(SystemClock.elapsedRealtimeNanos() - begin)
            val frame = analyzer.analyze(bitmap, now, pixels = pixels, thermalHeadroom = headroom)
            gate.recorded(now, headroom, frame)
            record(now, begin)
            events.onShot(LiveShot(frame, Guidance.lightingHint(luma / 255f), bitmap.width, bitmap.height))
        } catch (_: Exception) {
            gate.stop()
            events.onError()
        } finally {
            image.close()
        }
    }

    /** Fills [upright] and returns its pixels. */
    private fun convert(image: ImageProxy): IntArray {
        val crop = image.cropRect
        val plane = image.planes.first()
        val rotation = image.imageInfo.rotationDegrees
        check(plane.pixelStride == 4)
        val pixels = rgba.convert(plane.buffer, plane.rowStride, crop.left, crop.top, crop.width(), crop.height(), rotation)
        val swap = rotation == 90 || rotation == 270
        val width = if (swap) crop.height() else crop.width()
        val height = if (swap) crop.width() else crop.height()
        val old = upright
        val bitmap = if (old == null || old.width != width || old.height != height) {
            old?.recycle()
            Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { upright = it }
        } else {
            old
        }
        bitmap.setPixels(pixels, 0, width, 0, 0, width, height)
        return pixels
    }

    fun analyzeAr(source: ArCameraFrame) {
        val bitmap = source.bitmap
        val analyzer = processor
        val ar = guide
        if (analyzer == null || ar == null) {
            bitmap.recycle()
            return
        }
        try {
            val now = source.timestampMs
            val begin = SystemClock.elapsedRealtimeNanos()
            val headroom = thermal.at(now)
            if (!source.anchored) aim(source, analyzer, now)
            val pose = ar.pose(source.anchor, source.cameraPosition)
            val frame = pose?.let { analyzer.analyze(bitmap, now, it, source.depth, source.pixels, headroom) }
            val progress = ar.observe(source.anchor, source.cameraPosition, !frame?.leaves.isNullOrEmpty())
            gate.recorded(now, headroom, frame)
            sectors = progress.covered.size
            record(now, begin)
            val light = Guidance.lightingHint(meanLuma(bitmap, source.pixels) / 255f)
            val lost = waited(now, pose != null, source)
            events.onShot(LiveShot(frame, light, bitmap.width, bitmap.height, bitmap, progress))
            if (lost) events.onArLost()
        } catch (_: Exception) {
            gate.stop()
            bitmap.recycle()
            events.onArLost()
        }
    }

    /** Find the leaves only to say where the plant stands. The evidence starts with the anchor. */
    private fun aim(source: ArCameraFrame, analyzer: LiveFrameAnalyzer, now: Long) {
        if (!source.tracking || now < locateAt) return
        locateAt = now + LiveTuning.ANCHOR_RETRY_MS
        located = analyzer.locate(source.bitmap, source.pixels)
        anchoring.point(now, tracking = true, anchored = false, located)?.let(events::onAnchor)
    }

    /** AR may take its time while there is no plant in view, but a plant in view needs a pose soon. */
    private fun waited(now: Long, posed: Boolean, source: ArCameraFrame): Boolean {
        val step = (now - lastAr).coerceIn(0L, if (lastAr == 0L) 0L else LiveTuning.MAX_STEP_MS)
        lastAr = now
        if (posed) {
            arWaitMs = 0L
        } else if (!source.tracking || source.anchored || located.isNotEmpty()) {
            arWaitMs += step
        }
        if (arWaitMs < AR_PATIENCE_MS) return false
        gate.stop()
        return true
    }

    /** The gate is closed after an error or a lost AR session. Another camera opens it again. */
    fun reopen() {
        arWaitMs = 0L
        gate.recorded(0L, null, null)
    }

    private fun record(now: Long, begin: Long) {
        val spent = SystemClock.elapsedRealtimeNanos() - begin
        totalNs += spent
        if (spent > 0L) runCatching { hintSession?.reportActualWorkDuration(spent) }
        if (count == 0) started = now
        count++
        last = now
        if (!watched) return
        if (peakPssMb == null || now - lastMemoryCheck >= 5_000) {
            lastMemoryCheck = now
            val pss = Debug.getPss() / 1024
            if (pss > 0) peakPssMb = maxOf(peakPssMb ?: 0, pss.toInt())
        }
        if (now - lastSample >= 500) {
            lastSample = now
            events.onSample(processor?.snapshot(metrics()) ?: metrics())
        }
    }

    private fun metrics() = LiveSessionReport(
        deviceModel = Build.MODEL,
        elapsedMs = last - started,
        frames = count,
        meanAnalysisMs = totalNs / 1e6 / count.coerceAtLeast(1),
        thermalStatus = power?.currentThermalStatus ?: 0,
        inputSize = detector?.inputSize,
        modelVersion = detector?.modelVersion,
        arSectors = sectors,
        peakMemoryMb = peakPssMb,
        convertMeanMs = convertTiming.aggregate().meanMs,
        convertP90Ms = convertTiming.aggregate().p90Ms,
        thermalStart = thermal.first,
        thermalEnd = thermal.latest,
        xnnpackThreads = CpuThreadRule.choose(Runtime.getRuntime().availableProcessors()),
        fallbackReason = failure,
    )

    fun finish(reason: EndReason): LiveReview? = processor?.finish(metrics(), reason)

    fun close() {
        gate.stop()
        runCatching { hintSession?.close() }
        processor = null
        upright?.recycle()
        detector?.close()
        aqua?.close()
    }

    private fun meanLuma(image: Bitmap, pixels: IntArray?): Int {
        var total = 0
        var n = 0
        for (y in 0 until image.height step 32) {
            for (x in 0 until image.width step 32) {
                val pixel = pixels?.get(y * image.width + x) ?: image.getPixel(x, y)
                total += (77 * (pixel shr 16 and 255) + 150 * (pixel shr 8 and 255) + 29 * (pixel and 255)) shr 8
                n++
            }
        }
        return total / n
    }

    /** Rotation-independent mean luminance on a sparse grid. Respect row padding. */
    private fun meanLuma(image: ImageProxy): Int {
        val plane = image.planes.first()
        val pixels = plane.buffer
        val crop = image.cropRect
        var total = 0
        var n = 0
        for (y in crop.top until crop.bottom step 16) {
            for (x in crop.left until crop.right step 16) {
                val offset = y * plane.rowStride + x * plane.pixelStride
                val red = pixels.get(offset).toInt() and 255
                val green = pixels.get(offset + 1).toInt() and 255
                val blue = pixels.get(offset + 2).toInt() and 255
                total += (77 * red + 150 * green + 29 * blue) shr 8
                n++
            }
        }
        return total / n
    }

    private companion object {
        /** After this long without the plant's place in space the walk around it gives up. */
        const val AR_PATIENCE_MS = 12_000L
    }
}
