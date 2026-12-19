package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.os.SystemClock
import android.util.Size
import androidx.appcompat.app.AppCompatActivity
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.UseCaseGroup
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
import com.plantdiseases.app.util.live.LiveFrameAnalyzer
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Deferred

/** The camera, interpreters and in-memory evidence belong to one foreground pass. */
internal class LiveScanController(
    private val activity: AppCompatActivity,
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
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var analyzer: PassAnalyzer? = null

    @Volatile
    private var generation = 0

    /** Never rely on model download latency for releasing the previous camera. */
    suspend fun awaitCameraRelease() {
        releasingAr?.await()
    }

    /** A null input size means the authorized manifest was missing or the install failed. */
    fun start(inputSize: Int?) {
        val session = ++generation
        previewView.doOnLayout {
            if (generation != session) return@doOnLayout
            val future = ProcessCameraProvider.getInstance(activity)
            future.addListener({
                if (generation != session) return@addListener
                try {
                    val camera = future.get()
                    provider = camera
                    val stream = Preview.Builder().build()
                    preview = stream
                    stream.setSurfaceProvider(previewView.surfaceProvider)
                    val frames = ImageAnalysis.Builder()
                        .setResolutionSelector(
                            ResolutionSelector.Builder().setResolutionStrategy(
                                ResolutionStrategy(Size(1280, 960), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER),
                            ).build(),
                        )
                        .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build()
                    analysis = frames
                    val pass = PassAnalyzer(session, inputSize)
                    analyzer = pass
                    frames.setAnalyzer(worker, pass)
                    // Both use cases see the same field of view. The analyzer applies its
                    // viewport crop before rotation, so normalized boxes map to the preview.
                    val group = UseCaseGroup.Builder()
                        .setViewPort(checkNotNull(previewView.viewPort))
                        .addUseCase(stream)
                        .addUseCase(frames)
                        .build()
                    camera.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA, group)
                } catch (_: Exception) {
                    onError()
                }
            }, main)
        }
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
        }, { main.execute { if (session == generation) onError() } })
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
    ) : ImageAnalysis.Analyzer {
        private val power = activity.getSystemService(PowerManager::class.java)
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

        private fun loadModels() {
            val size = inputSize ?: return
            val leaf = LeafDetector.create(activity.applicationContext, size) ?: return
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
                if (count > 0 && now - last < 100) return
                if (count == 0) {
                    loadModels()
                    started = now
                }
                val begin = SystemClock.elapsedRealtimeNanos()
                val luma = meanLuma(image)
                val frame = processor?.let { analyzer ->
                    val upright = uprightImage(image)
                    try {
                        analyzer.analyze(upright, now)
                    } finally {
                        upright.recycle()
                    }
                }
                record(now, begin, luma, frame)
                if (frame != null) main.execute { if (session == generation) onFrame(frame) }
            } catch (_: Exception) {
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
                val frame = pose?.let { processor?.analyze(bitmap, now, it, source.depth) }
                val progress = ar.observe(source.anchor, source.cameraPosition, attempted, !frame?.leaves.isNullOrEmpty())
                sectors = progress.covered.size
                record(now, begin, meanLuma(bitmap), frame)
                main.execute {
                    if (session == generation) onArFrame(frame, bitmap, progress) else bitmap.recycle()
                }
            } catch (_: Exception) {
                bitmap.recycle()
                main.execute { if (session == generation) onError() }
            }
        }

        private fun record(now: Long, begin: Long, luma: Int, frame: LiveFrame?) {
            totalNs += SystemClock.elapsedRealtimeNanos() - begin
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
        )

        fun finish(): LiveReview? {
            if (count == 0) return null
            val metrics = metrics()
            return processor?.finish(metrics) ?: LiveReview(metrics.copy(completed = true), LiveCandidates())
        }

        fun close() {
            detector?.close()
            aqua?.close()
        }
    }

    private fun uprightImage(image: ImageProxy): Bitmap {
        val raw = image.toBitmap()
        val crop = image.cropRect
        val rotation = Matrix().apply { setRotate(image.imageInfo.rotationDegrees.toFloat()) }
        val upright = Bitmap.createBitmap(raw, crop.left, crop.top, crop.width(), crop.height(), rotation, true)
        if (upright !== raw) raw.recycle()
        return upright
    }

    private fun meanLuma(image: Bitmap): Int {
        var total = 0
        var n = 0
        for (y in 0 until image.height step 32) {
            for (x in 0 until image.width step 32) {
                val pixel = image.getPixel(x, y)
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
