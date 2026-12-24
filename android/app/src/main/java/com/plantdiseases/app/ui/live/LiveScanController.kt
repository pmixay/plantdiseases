package com.plantdiseases.app.ui.live

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Size
import androidx.appcompat.app.AppCompatActivity
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraState
import androidx.camera.core.FocusMeteringAction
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
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.util.live.AnchorPoint
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.AutoZoom
import com.plantdiseases.app.util.live.EndReason
import com.plantdiseases.app.util.live.LeafMetering
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.LiveTuning
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlinx.coroutines.launch

/**
 * The camera of the scan screen and the pass that reads it. The camera opens before the models are
 * known, and [begin] starts a pass on it later. Main thread only.
 */
internal class LiveScanController(
    private val activity: AppCompatActivity,
    private val preview: PreviewView,
    private val screen: Screen,
) {
    interface Screen {
        /** The models are loaded. False: this phone cannot run them. */
        fun onModels(usable: Boolean)

        fun onShot(shot: LiveShot)

        fun onSample(report: LiveSessionReport)

        /** The pass goes on with the ordinary camera. */
        fun onArLost()

        fun onCameraError()

        /** The models failed on a picture. The pass is over. */
        fun onPassError()
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val main = ContextCompat.getMainExecutor(activity)
    private val handler = Handler(Looper.getMainLooper())
    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var opening = false
    private var released = false
    private var stream: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var arCamera: ArCameraController? = null
    private var arClosed: ArCameraController? = null
    private var metering = LeafMetering()
    private var autoZoom = AutoZoom()

    /** The zoom ratio the pass knows about, and the one the camera is asked for. */
    private var zoom = 1f
    private var wantedZoom = 1f
    private var zooming = false
    private var pinched = false

    /** The end of the pass came while the screen was covered. */
    private var heldEnd: LiveShot? = null

    @Volatile
    private var worker: LiveScanWorker? = null

    @Volatile
    private var paused = false

    /** A pass is loaded or loading. */
    val running get() = worker != null
    val inAr get() = arCamera != null

    /** The phone has a light next to its back camera. */
    var hasTorch = false
        private set

    /** The staff panel is open. */
    var watched = false
        set(value) {
            field = value
            worker?.watched = value
        }

    private val busy = Runnable { failCamera() }

    /** Shows the camera picture. Does nothing while it is open already. */
    fun openCamera() {
        if (released || opening || camera != null || arCamera != null) return
        opening = true
        activity.lifecycleScope.launch {
            // ARCore frees the camera on its own thread.
            while (true) {
                val closing = arClosed ?: break
                closing.released.await()
                if (arClosed === closing) arClosed = null
            }
            preview.doOnLayout { bindCamera() }
        }
    }

    private fun bindCamera() {
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            opening = false
            if (released || arCamera != null) return@addListener
            try {
                val cameras = future.get()
                provider = cameras
                val back = CameraSelector.DEFAULT_BACK_CAMERA.filter(cameras.availableCameraInfos).first()
                val stabilize = Preview.getPreviewCapabilities(back).isStabilizationSupported
                try {
                    bind(cameras, stabilize)
                } catch (error: IllegalArgumentException) {
                    if (!stabilize) throw error
                    // Some stream combinations disallow stabilization even on capable devices.
                    closeCamera()
                    bind(cameras, false)
                }
            } catch (_: Exception) {
                failCamera()
            }
        }, main)
    }

    private fun bind(cameras: ProcessCameraProvider, stabilize: Boolean) {
        val resolution = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(
                ResolutionStrategy(Size(1920, 1440), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER),
            )
            .build()
        val picture = Preview.Builder()
            .setResolutionSelector(resolution)
            .apply { if (stabilize) setPreviewStabilizationEnabled(true) }
            .build()
        stream = picture
        picture.setSurfaceProvider(preview.surfaceProvider)
        val frames = ImageAnalysis.Builder()
            .setResolutionSelector(resolution)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
        analysis = frames
        frames.setAnalyzer(executor, ::analyze)
        val group = UseCaseGroup.Builder()
            .setViewPort(checkNotNull(preview.viewPort))
            .addUseCase(picture)
            .addUseCase(frames)
            .build()
        val opened = cameras.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA, group)
        camera = opened
        hasTorch = opened.cameraInfo.hasFlashUnit()
        zooming = false
        // CameraX continuous-picture AF is the repeating mode. Do not pin a Camera2 override:
        // it would also override the temporary AUTO mode needed by startFocusAndMetering.
        opened.cameraControl.cancelFocusAndMetering()
        watch(opened)
    }

    private fun analyze(image: ImageProxy) {
        val current = worker
        if (current == null || paused) image.close() else current.analyze(image)
    }

    /** CameraX waits without a word while another app, such as a video call, holds the camera. */
    private fun watch(opened: Camera) {
        opened.cameraInfo.cameraState.observe(activity) { state ->
            if (camera !== opened) return@observe
            handler.removeCallbacks(busy)
            if (state.error?.type == CameraState.ErrorType.CRITICAL) {
                failCamera()
            } else if (state.type == CameraState.Type.PENDING_OPEN && !paused) {
                handler.postDelayed(busy, BUSY_MS)
            }
        }
    }

    private fun failCamera() {
        if (released || arCamera != null) return
        closeCamera()
        screen.onCameraError()
    }

    private fun closeCamera() {
        handler.removeCallbacks(busy)
        camera?.cameraInfo?.cameraState?.removeObservers(activity)
        camera = null
        analysis?.clearAnalyzer()
        stream?.let { provider?.unbind(it) }
        analysis?.let { provider?.unbind(it) }
        analysis = null
        stream = null
        // A camera opens at its own zoom. The pass hears about the change from the first picture.
        zooming = false
    }

    /** Starts a new pass and loads its models. [Screen.onModels] tells when it can look at pictures. */
    fun begin(graphs: LiveGraphs) {
        drop()
        wantedZoom = 1f
        if (camera == null) zoom = 1f else applyZoom()
        start(graphs, ar = false)
    }

    private fun start(graphs: LiveGraphs, ar: Boolean): LiveScanWorker {
        metering = LeafMetering()
        autoZoom = AutoZoom(maxZoom())
        pinched = false
        val events = PassEvents()
        val next = LiveScanWorker(activity.applicationContext, graphs, ar, events)
        events.source = next
        next.watched = watched
        worker = next
        executor.execute(next::load)
        return next
    }

    /** A new pass around the plant. ARCore takes the camera over from CameraX. */
    fun beginAr(core: ArCoreSessionController, width: Int, height: Int, rotation: Int) {
        drop()
        closeCamera()
        val pass = start(LiveGraphs(AR_INPUT_SIZE), ar = true)
        val taken = AtomicBoolean()
        lateinit var source: ArCameraController
        source = ArCameraController(
            core,
            onFrame = { frame -> if (taken.compareAndSet(false, true)) submit(pass, frame, taken) else frame.bitmap.recycle() },
            onError = { main.execute { loseAr(source) } },
            ready = { !paused && !taken.get() && pass.ready(SystemClock.elapsedRealtime()) },
        )
        arCamera = source
        if (!source.start(width, height, rotation)) loseAr(source)
    }

    /** Submission goes through the main thread, in order with stopping. Only one picture waits. */
    private fun submit(pass: LiveScanWorker, frame: ArCameraFrame, taken: AtomicBoolean) = main.execute {
        val picture = frame.bitmap
        when {
            worker !== pass || paused || arCamera == null -> {
                picture.recycle()
                taken.set(false)
            }
            // Nothing else shows the camera in AR, so the picture does not wait for the models.
            !pass.loaded -> {
                screen.onShot(LiveShot(null, null, picture.width, picture.height, picture))
                taken.set(false)
            }
            else -> executor.execute {
                try {
                    pass.analyzeAr(frame)
                } finally {
                    taken.set(false)
                }
            }
        }
    }

    private fun loseAr(source: ArCameraController) {
        if (arCamera !== source) return
        leaveAr()
        screen.onArLost()
    }

    /** Back to the ordinary camera. The pass keeps its photos. */
    fun leaveAr() {
        if (arCamera == null) return
        closeAr()
        worker?.let { pass ->
            executor.execute {
                pass.leaveAr()
                pass.reopen()
            }
        }
        openCamera()
    }

    private fun closeAr() {
        val source = arCamera ?: return
        arCamera = null
        arClosed = source
        source.close()
    }

    fun resizeAr(width: Int, height: Int, rotation: Int) {
        arCamera?.setViewport(width, height, rotation)
    }

    /** The pass waits with its photos. CameraX follows the lifecycle by itself, ARCore does not. */
    fun pause() {
        if (paused) return
        paused = true
        handler.removeCallbacks(busy)
        arCamera?.pause()
    }

    fun resume() {
        if (!paused) return
        paused = false
        arCamera?.resume()
        if (camera?.cameraInfo?.cameraState?.value?.type == CameraState.Type.PENDING_OPEN) {
            handler.postDelayed(busy, BUSY_MS)
        }
        heldEnd?.let {
            heldEnd = null
            screen.onShot(it)
        }
    }

    fun setTorch(on: Boolean) {
        val source = arCamera
        if (source != null) source.setTorch(on) else camera?.cameraControl?.enableTorch(on)
    }

    fun tap(id: Int?, x: Float, y: Float) {
        val pass = worker ?: return
        executor.execute { pass.lock(id) }
        if (camera != null) {
            metering.tapped(SystemClock.elapsedRealtime())
            focus(x, y)
        }
    }

    private fun focus(x: Float, y: Float) {
        val opened = camera ?: return
        val point = preview.meteringPointFactory.createPoint(x, y)
        val flags = FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE
        val action = FocusMeteringAction.Builder(point, flags)
            .setAutoCancelDuration(2, TimeUnit.SECONDS)
            .build()
        if (opened.cameraInfo.isFocusMeteringSupported(action)) opened.cameraControl.startFocusAndMetering(action)
    }

    private fun follow(frame: LiveFrame) {
        if (frame.lockedId != null && frame.leaves.none { it.locked }) return
        metering.target(frame.leaves, SystemClock.elapsedRealtime())?.let {
            focus(it.centerX * preview.width, it.centerY * preview.height)
        }
    }

    /** A pinch leaves the zoom to the user for the rest of the pass. */
    fun pinch(factor: Float) {
        if (camera == null || !factor.isFinite() || factor <= 0f) return
        pinched = true
        zoomTo(wantedZoom * factor)
    }

    private fun maxZoom() = camera?.cameraInfo?.zoomState?.value?.maxZoomRatio ?: LiveTuning.ZOOM_MAX

    private fun zoomTo(ratio: Float) {
        wantedZoom = ratio.coerceIn(1f, maxZoom().coerceAtLeast(1f))
        applyZoom()
    }

    /** One change at a time: CameraX cancels an earlier one, and the pass must hear about each that happened. */
    private fun applyZoom() {
        val opened = camera ?: return
        val next = wantedZoom
        if (zooming || abs(next - zoom) < ZOOM_EPSILON) return
        zooming = true
        val future = opened.cameraControl.setZoomRatio(next)
        future.addListener({
            if (camera === opened) {
                zooming = false
                if (runCatching { future.get() }.isSuccess) zoomed(next) else wantedZoom = zoom
                applyZoom()
            }
        }, main)
    }

    private fun zoomed(ratio: Float) {
        val change = ratio / zoom
        zoom = ratio
        worker?.let { pass -> executor.execute { pass.rescale(change) } }
    }

    /** A camera that was closed in between comes back at its own zoom. Tell the pass, then restore it. */
    private fun checkZoom() {
        val actual = camera?.cameraInfo?.zoomState?.value?.zoomRatio ?: return
        if (zooming || abs(actual - zoom) < ZOOM_EPSILON) return
        zoomed(actual)
        applyZoom()
    }

    private fun lookedAt(shot: LiveShot) {
        val frame = shot.frame ?: return
        if (camera == null) return
        checkZoom()
        follow(frame)
        val sizes = AutoZoom.sizes(frame.leaves, shot.width, shot.height)
        if (zooming) return
        autoZoom.update(SystemClock.elapsedRealtime(), sizes, zoom, pinched)?.let(::zoomTo)
    }

    /** Ends the pass behind any picture still being looked at. The camera picture stays on. */
    fun finish(reason: EndReason, onComplete: (LiveReview?) -> Unit) {
        val pass = worker ?: return onComplete(null)
        worker = null
        closeAr()
        executor.execute {
            val review = runCatching { pass.finish(reason) }.getOrNull()
            pass.close()
            main.execute { if (released) review?.clear() else onComplete(review) }
        }
    }

    /** Forgets the pass and its photos. */
    fun drop() {
        closeAr()
        heldEnd = null
        val pass = worker ?: return
        worker = null
        pass.stop()
        executor.execute(pass::close)
    }

    fun release() {
        drop()
        released = true
        closeCamera()
        executor.shutdown()
    }

    /** Events of a pass that is already over are dropped, with their pictures. */
    private inner class PassEvents : LiveScanWorker.Events {
        lateinit var source: LiveScanWorker

        private fun post(gone: () -> Unit = {}, event: () -> Unit) =
            main.execute { if (worker === source) event() else gone() }

        override fun onReady(usable: Boolean) = post { screen.onModels(usable) }

        override fun onShot(shot: LiveShot) = post({ shot.picture?.recycle() }) {
            if (paused || (shot.picture != null && arCamera == null)) {
                shot.picture?.recycle()
                // The pass takes no pictures after its end, so nothing would bring the end up again.
                if (paused && shot.frame?.endReason != null) heldEnd = LiveShot(shot.frame, null, shot.width, shot.height)
            } else {
                lookedAt(shot)
                screen.onShot(shot)
            }
        }

        override fun onSample(report: LiveSessionReport) = post { screen.onSample(report) }

        override fun onAnchor(point: AnchorPoint) = post { arCamera?.anchorAt(point) }

        override fun onArLost() = post { arCamera?.let(::loseAr) }

        override fun onError() = post {
            drop()
            screen.onPassError()
        }
    }

    companion object {
        /** The walk needs the larger graph: its leaves are farther away. */
        const val AR_INPUT_SIZE = 640
        private const val BUSY_MS = 5_000L
        private const val ZOOM_EPSILON = 0.01f
    }
}
