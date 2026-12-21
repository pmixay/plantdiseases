package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.os.PerformanceHintManager
import android.os.Process
import android.os.SystemClock
import android.util.Size
import androidx.camera.core.Camera
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.UseCaseGroup
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.core.view.doOnLayout
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.ArScanGuide
import com.plantdiseases.app.util.live.Guidance
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafDetector
import com.plantdiseases.app.util.live.LiveCandidates
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveFrameGate
import com.plantdiseases.app.util.live.LiveFrameAnalyzer
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.ThermalSampler
import com.plantdiseases.app.util.live.TimingSamples
import com.plantdiseases.app.util.live.CpuThreadRule
import com.plantdiseases.app.util.live.LeafMetering
import com.plantdiseases.app.util.live.UprightRgba
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Deferred

/** The camera, interpreters and in-memory evidence belong to one foreground pass. */
internal class LiveScanController(
    private val activity: LiveScanActivity,
    private val previewView: PreviewView,
    private val onArFrame: (LiveFrame?, Bitmap, ArProgress) -> Unit,
    private val onFrame: (LiveFrame) -> Unit,
    private val onSample: (Sample) -> Unit,
    private val onError: () -> Unit,
) {
    data class Sample(
        val metrics: LiveSessionReport,
        val visible: Int,
        val hint: Hint?,
        val judging: Boolean,
    )

    private val worker = Executors.newSingleThreadExecutor()
    private val main = ContextCompat.getMainExecutor(activity)
    private var arCamera: ArCameraController? = null
    private var releasingAr: Deferred<Unit>? = null
    private var provider: ProcessCameraProvider? = null
    private var boundCamera: Camera? = null
    private var metering = LeafMetering()
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var analyzer: PassAnalyzer? = null
    val running get() = analyzer != null

    @Volatile
    private var generation = 0

    /** Never rely on model download latency for releasing the previous camera. */
    suspend fun awaitCameraRelease() {
        releasingAr?.await()
    }

    /** A null input size means the authorized manifest was missing or the install failed. */
    suspend fun start(inputSize: Int?) {
        val session = ++generation
        val large = inputSize == 320 && activity.liveModels.sync(activity.applicationContext, 640).getOrDefault(false)
        if (session != generation) return
        metering = LeafMetering()
        previewView.doOnLayout {
            if (generation != session) return@doOnLayout
            val future = ProcessCameraProvider.getInstance(activity)
            future.addListener({
                if (generation != session) return@addListener
                try {
                    val camera = future.get()
                    provider = camera
                    val back = CameraSelector.DEFAULT_BACK_CAMERA.filter(camera.availableCameraInfos).first()
                    val stabilize = Preview.getPreviewCapabilities(back).isStabilizationSupported
                    val pass = PassAnalyzer(session, inputSize, verifiedLarge = large)
                    analyzer = pass
                    try {
                        bind(camera, pass, stabilize)
                    } catch (error: IllegalArgumentException) {
                        if (!stabilize) throw error
                        // Some stream combinations disallow stabilization even on capable devices.
                        analysis?.clearAnalyzer()
                        preview?.let { camera.unbind(it) }
                        analysis?.let { camera.unbind(it) }
                        bind(camera, pass, false)
                    }
                } catch (_: Exception) {
                    onError()
                }
            }, main)
        }
    }

    private fun bind(provider: ProcessCameraProvider, pass: PassAnalyzer, stabilize: Boolean) {
        val resolution = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(
                ResolutionStrategy(Size(1920, 1440), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER),
            )
            .build()
        val stream = Preview.Builder()
            .setResolutionSelector(resolution)
            .apply { if (stabilize) setPreviewStabilizationEnabled(true) }
            .build()
        preview = stream
        stream.setSurfaceProvider(previewView.surfaceProvider)
        val frames = ImageAnalysis.Builder()
            .setResolutionSelector(resolution)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
        analysis = frames
        frames.setAnalyzer(worker, pass)
        val group = UseCaseGroup.Builder()
            .setViewPort(checkNotNull(previewView.viewPort))
            .addUseCase(stream)
            .addUseCase(frames)
            .build()
        boundCamera = provider.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA, group)
        // CameraX continuous-picture AF is the repeating mode. Do not pin a Camera2 override:
        // it would also override the temporary AUTO mode needed by startFocusAndMetering.
        boundCamera?.cameraControl?.cancelFocusAndMetering()
    }

    fun tap(id: Int?, x: Float, y: Float) {
        val pass = analyzer ?: return
        worker.execute { pass.lock(id) }
        if (boundCamera != null) {
            metering.tapped(SystemClock.elapsedRealtime())
            focus(x, y)
        }
    }

    private fun focus(x: Float, y: Float) {
        val camera = boundCamera ?: return
        val point = previewView.meteringPointFactory.createPoint(x, y)
        val flags = FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE
        val action = FocusMeteringAction.Builder(point, flags)
            .setAutoCancelDuration(2, TimeUnit.SECONDS)
            .build()
        if (camera.cameraInfo.isFocusMeteringSupported(action)) camera.cameraControl.startFocusAndMetering(action)
    }

    private fun showFrame(frame: LiveFrame) {
        if (frame.lockedId == null || frame.leaves.any { it.locked }) {
            metering.target(frame.leaves, SystemClock.elapsedRealtime())?.let {
                focus(it.centerX * previewView.width, it.centerY * previewView.height)
            }
        }
        onFrame(frame)
    }

    /** ARCore is the sole camera owner. Only one bitmap may be waiting for inference. */
    fun startAr(inputSize: Int, core: ArCoreSessionController, width: Int, height: Int, rotation: Int) {
        val session = ++generation
        val pass = PassAnalyzer(session, inputSize, ArScanGuide())
        analyzer = pass
        val busy = AtomicBoolean()
        val attempt = AtomicBoolean()
        val source = ArCameraController(core, { frame ->
            if (frame.anchorRequested) attempt.set(true)
            if (session != generation || !busy.compareAndSet(false, true)) {
                frame.bitmap.recycle()
            } else {
                // Serialize submission with stop/release on the main thread.
                main.execute {
                    if (session != generation) {
                        frame.bitmap.recycle()
                    } else {
                        worker.execute {
                            try {
                                pass.analyzeAr(frame, attempt.getAndSet(false))
                            } finally {
                                busy.set(false)
                            }
                        }
                    }
                }
            }
        }, { main.execute { if (session == generation) onError() } }, {
            session == generation && !busy.get() && pass.gate.ready(SystemClock.elapsedRealtime())
        })
        arCamera = source
        if (!source.start(width, height, rotation) && session == generation) onError()
    }

    fun requestAnchor() {
        arCamera?.requestAnchor()
    }

    fun resizeAr(width: Int, height: Int, rotation: Int) {
        if (width > 0 && height > 0) arCamera?.setViewport(width, height, rotation)
    }

    /** Serialize finalization and close behind any in-flight classify call. */
    fun stop(onComplete: ((LiveReview?) -> Unit)? = null) {
        val stopped = ++generation
        arCamera?.let {
            releasingAr = it.released
            it.close()
        }
        arCamera = null
        boundCamera = null
        analysis?.clearAnalyzer()
        preview?.let { provider?.unbind(it) }
        analysis?.let { provider?.unbind(it) }
        analysis = null
        preview = null
        provider = null
        val pass = analyzer
        analyzer = null
        worker.execute {
            val review = try {
                if (onComplete != null && generation == stopped) pass?.finish() else null
            } finally {
                pass?.close()
            }
            if (onComplete != null) {
                main.execute {
                    if (generation == stopped) onComplete(review) else review?.clear()
                }
            }
        }
    }

    fun release() {
        stop()
        worker.shutdown()
    }

    private inner class PassAnalyzer(
        private val session: Int,
        private val inputSize: Int?,
        private val guide: ArScanGuide? = null,
        private val verifiedLarge: Boolean = false,
    ) : ImageAnalysis.Analyzer {
        val gate = LiveFrameGate(ar = guide != null)
        private val power = activity.getSystemService(PowerManager::class.java)
        private val rgba = UprightRgba()
        private var upright: Bitmap? = null
        private var detector: LeafDetector? = null
        private var aqua: AquaClassifier? = null
        private var processor: LiveFrameAnalyzer? = null
        private var started = 0L
        private var last = 0L
        private var lastUpdate = 0L
        private var count = 0
        private var totalNs = 0L
        private var sectors: Int? = null
        private var peakPssMb: Int? = null
        private var lastMemoryCheck = 0L
        private val convertTiming = TimingSamples()
        private var hintSession: PerformanceHintManager.Session? = null
        private val thermal = ThermalSampler {
            if (Build.VERSION.SDK_INT >= 30) runCatching { power?.getThermalHeadroom(10) }.getOrNull() else null
        }

        fun lock(id: Int?) {
            if (session == generation) processor?.lock(id)
        }

        /** Runs on the analysis worker, so the hint session tracks the thread doing the work. */
        private fun loadModels() {
            if (Build.VERSION.SDK_INT >= 31) {
                hintSession = runCatching {
                    activity.getSystemService(PerformanceHintManager::class.java)
                        ?.createHintSession(intArrayOf(Process.myTid()), 100_000_000L)
                }.getOrNull()
            }
            val size = inputSize ?: return
            val leaf = LeafDetector.create(activity.applicationContext, size, verifiedLarge) ?: return
            detector = leaf
            val installed = AquaClassifier.create(activity.applicationContext)
            if (installed?.classNames?.toSet() == CANONICAL_ANALYSIS_CLASS_KEYS) {
                aqua = installed
            } else {
                installed?.close()
            }
            processor = LiveFrameAnalyzer(leaf, aqua)
        }

        override fun analyze(image: ImageProxy) {
            try {
                if (session != generation || image.cropRect.isEmpty) return
                val now = SystemClock.elapsedRealtime()
                if (!gate.ready(now)) return
                val headroom = thermal.at(now)
                if (count == 0) {
                    loadModels()
                    started = now
                }
                val begin = SystemClock.elapsedRealtimeNanos()
                val luma = meanLuma(image)
                val frame = processor?.let { analyzer ->
                    val conversionStart = SystemClock.elapsedRealtimeNanos()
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
                    convertTiming.addNanos(SystemClock.elapsedRealtimeNanos() - conversionStart)
                    analyzer.analyze(bitmap, now, pixels = pixels, thermalHeadroom = headroom)
                }
                gate.recorded(now, headroom, frame, null)
                record(now, begin, luma, frame)
                if (frame != null) main.execute { if (session == generation) showFrame(frame) }
            } catch (_: Exception) {
                // A failed first frame still has count == 0. Do not reopen
                // its models while the main thread is handling the error.
                gate.stop()
                main.execute { if (session == generation) onError() }
            } finally {
                image.close()
            }
        }

        fun analyzeAr(source: ArCameraFrame, attempted: Boolean) {
            val bitmap = source.bitmap
            if (session != generation) {
                bitmap.recycle()
                return
            }
            try {
                val now = source.timestampMs
                if (count == 0) {
                    loadModels()
                    started = now
                }
                val begin = SystemClock.elapsedRealtimeNanos()
                val ar = checkNotNull(guide)
                val pose = ar.pose(source.anchor, source.cameraPosition)
                val headroom = thermal.at(now)
                val frame = pose?.let { processor?.analyze(bitmap, now, it, source.depth, source.pixels, headroom) }
                val progress = ar.observe(source.anchor, source.cameraPosition, attempted, !frame?.leaves.isNullOrEmpty())
                gate.recorded(now, headroom, frame, progress)
                sectors = progress.covered.size
                record(now, begin, meanLuma(bitmap, source.pixels), frame)
                main.execute {
                    if (session == generation) onArFrame(frame, bitmap, progress) else bitmap.recycle()
                }
            } catch (_: Exception) {
                gate.stop()
                bitmap.recycle()
                main.execute { if (session == generation) onError() }
            }
        }

        private fun record(now: Long, begin: Long, luma: Int, frame: LiveFrame?) {
            val spent = SystemClock.elapsedRealtimeNanos() - begin
            totalNs += spent
            if (Build.VERSION.SDK_INT >= 31 && spent > 0L) runCatching { hintSession?.reportActualWorkDuration(spent) }
            count++
            last = now
            if (count == 1 || now - lastMemoryCheck >= 5_000) {
                lastMemoryCheck = now
                val pss = Debug.getPss() / 1024
                if (pss > 0) peakPssMb = maxOf(peakPssMb ?: 0, pss.toInt())
            }
            if (count == 1 || now - lastUpdate >= 500) {
                lastUpdate = now
                val hint = Guidance.lightingHint(luma / 255f) ?: frame?.hint
                val sample = Sample(processor?.snapshot(metrics()) ?: metrics(), frame?.leaves?.size ?: 0, hint, processor?.hasAqua == true)
                main.execute { if (session == generation) onSample(sample) }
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
        )

        fun finish(): LiveReview? {
            if (count == 0) return null
            val metrics = metrics()
            return processor?.finish(metrics) ?: LiveReview(metrics.copy(completed = true), LiveCandidates())
        }

        fun close() {
            if (Build.VERSION.SDK_INT >= 31) runCatching { hintSession?.close() }
            upright?.recycle()
            detector?.close()
            aqua?.close()
        }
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
}
