package com.plantdiseases.app.ui.live

import android.app.ActivityManager
import android.graphics.Rect
import android.media.Image
import android.opengl.GLSurfaceView
import android.os.Build
import android.os.Debug
import android.os.PerformanceHintManager
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.camera.core.ImageProxy
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.repository.LiveModels
import com.plantdiseases.app.util.AquaClassifier
import com.plantdiseases.app.util.AquaModelManager
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.ArView
import com.plantdiseases.app.util.live.BoxMotion
import com.plantdiseases.app.util.live.CameraMotion
import com.plantdiseases.app.util.live.CpuThreadRule
import com.plantdiseases.app.util.live.DetectorStill
import com.plantdiseases.app.util.live.Guidance
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafDetector
import com.plantdiseases.app.util.live.LeafMetering
import com.plantdiseases.app.util.live.LiveCandidates
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveFrameAnalyzer
import com.plantdiseases.app.util.live.LivePipeline
import com.plantdiseases.app.util.live.LiveReview
import com.plantdiseases.app.util.live.LiveSessionReport
import com.plantdiseases.app.util.live.PassMeter
import com.plantdiseases.app.util.live.PhoneAim
import com.plantdiseases.app.util.live.PhoneTilt
import com.plantdiseases.app.util.live.SensorClock
import com.plantdiseases.app.util.live.StillImage
import com.plantdiseases.app.util.live.StillRule
import com.plantdiseases.app.util.live.ThermalSampler
import com.plantdiseases.app.util.live.YuvPlane
import com.plantdiseases.app.util.live.YuvPlanes
import java.util.concurrent.ExecutorService
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/**
 * One scan at a time, in 2D or in AR: the camera, the detector and the evidence in memory. The
 * camera opens at once and the detector joins when its models are ready. The open models outlive a
 * pass, so a restart in the same screen does not load them again.
 *
 * Every function belongs to the main thread, and so does every callback.
 */
internal class LiveScanController(
    private val activity: ComponentActivity,
    previewView: PreviewView,
    private val onFrame: (LiveFrame) -> Unit,
    private val onSample: (Sample) -> Unit,
    private val onAr: (ArProgress) -> Unit,
    private val onError: () -> Unit,
) {
    enum class Models {
        LOADING,
        READY,

        /** Not allowed, or nothing runs on this phone. In 2D the camera goes on without leaves. */
        NONE,
    }

    data class Sample(
        val metrics: LiveSessionReport,
        val visible: Int,
        val hint: Hint?,
        val judging: Boolean,
        val models: Models,
    )

    private val main = ContextCompat.getMainExecutor(activity)
    private val images = worker("live-camera")
    private val cpu = worker("live-cpu")
    private val gpu = worker("live-detector")

    /** For what may take its time: photos, memory and heat readings. */
    private val side = worker("live-side")
    private val camera = PlantCamera(activity, previewView)
    private val power = activity.getSystemService(PowerManager::class.java)

    /** Only used on the detector thread. */
    private var detector: LeafDetector? = null

    /** Only used on the CPU thread. */
    private var classifier: AquaClassifier? = null
    private var classifierSource: String? = null

    /** An AR scene frees the camera a moment after it is closed, and scenes can follow each other faster. */
    private val releases = mutableListOf<Deferred<Unit>>()
    private var pass: Pass? = null
    private var generation = 0

    /** Moves the boxes of the running pass, and of the last one while its picture is still shown. */
    var motion: BoxMotion = BoxMotion { it.box }
        private set

    /** Known when the first image has arrived. ARCore keeps the light to itself. */
    val hasTorch get() = camera.hasTorch

    fun start(models: Deferred<LiveModels?>) {
        val next = begin(ar = false, models)
        activity.lifecycleScope.launch {
            releases.toList().awaitAll()
            if (next === pass) {
                camera.open(images, next)
                next.watchCamera()
            }
        }
    }

    /** ARCore is the sole camera owner. Its scene draws the camera view and hands images over. */
    fun startAr(models: Deferred<LiveModels?>, core: ArCoreSessionController, view: GLSurfaceView) {
        val next = begin(ar = true, models)
        val scene = ArScene(activity, view, core, next)
        next.scene = scene
        releases.removeAll { it.isCompleted }
        releases += scene.released
        motion = scene
        scene.start()
    }

    private fun begin(ar: Boolean, models: Deferred<LiveModels?>): Pass {
        if (pass != null) stop()
        generation++
        val next = Pass(ar)
        pass = next
        motion = next.movement
        activity.lifecycleScope.launch {
            val allowed = try {
                models.await()
            } catch (_: CancellationException) {
                // The check was given up. This screen may still be open.
                ensureActive()
                null
            } catch (_: Exception) {
                null
            }
            if (next === pass) next.load(allowed)
        }
        return next
    }

    /** [x] and [y] are pixels in the camera view. A null [id] releases the leaf. */
    fun tap(id: Int?, x: Float, y: Float) {
        val current = pass ?: return
        cpu.execute { current.lock(id) }
        if (!current.ar) {
            current.metering.tapped(SystemClock.elapsedRealtime())
            camera.focus(x, y)
        }
    }

    /** AR only: takes what is in view now as the centre of the plant. */
    fun recentre() {
        pass?.scene?.recentre()
    }

    /** AR only: where the collected leaves are in the view, 0 to 1. For onDraw. */
    fun marks(): List<Pair<Float, Float>> = pass?.scene?.marks().orEmpty()

    fun torch(on: Boolean) = camera.torch(on)

    fun zoomBy(factor: Float) {
        camera.zoomBy(factor)?.let { pass?.aim?.zoom = it }
    }

    /** Ends the pass with what it has collected. The review may be sent. */
    fun finish(onComplete: (LiveReview?) -> Unit) = stop { review ->
        review?.markCovered()
        onComplete(review)
    }

    /** Ends the pass. Without [onComplete] everything it collected is dropped. */
    fun stop(onComplete: ((LiveReview?) -> Unit)? = null) {
        val stopped = ++generation
        val last = pass
        pass = null
        camera.close()
        last?.end()
        // Behind an update that is still being judged.
        cpu.execute {
            val review = last?.close(keep = onComplete != null)
            if (onComplete != null) {
                main.execute { if (generation == stopped) onComplete(review) else review?.clear() }
            }
        }
    }

    fun release() {
        stop()
        gpu.execute {
            detector?.close()
            detector = null
        }
        cpu.execute {
            classifier?.close()
            classifier = null
        }
        // Queued work still runs, and anything later is dropped.
        for (thread in listOf(images, cpu, gpu, side)) thread.shutdown()
    }

    private inner class Pass(val ar: Boolean) :
        LiveFrameAnalyzer.Listener,
        PlantCamera.Listener,
        ArScene.Host {
        val metering = LeafMetering()
        val movement = CameraMotion()

        @Volatile
        var scene: ArScene? = null
        private val meter = PassMeter(SystemClock.elapsedRealtime())
        private val clock = SensorClock()
        private val tilt = PhoneTilt()
        val aim = PhoneAim()
        private val stills = StillRule()

        @Volatile
        private var ended = false

        @Volatile
        private var models = Models.LOADING

        @Volatile
        private var analyzer: LiveFrameAnalyzer? = null

        @Volatile
        private var pipeline: LivePipeline? = null

        @Volatile
        private var headroom: Float? = null

        @Volatile
        private var sampledMs = 0L

        /** 2D only. When the newest camera image arrived. */
        @Volatile
        private var imageMs: Long? = null

        @Volatile
        private var directions: Int? = null

        @Volatile
        private var peakPssMb: Int? = null

        // The side thread only.
        private var measuredMs = 0L
        private val thermal = ThermalSampler { runCatching { power?.getThermalHeadroom(10) }.getOrNull() }

        // The CPU thread only.
        private var hints: PerformanceHintManager.Session? = null

        /** Whether results of this pass may still reach the screen. Main thread. */
        private val shown get() = this === pass

        fun lock(id: Int?) {
            if (!ended) analyzer?.lock(id)
        }

        /** The manifest allowed these graphs just now. Both models open while the camera already runs. */
        fun load(allowed: LiveModels?) {
            val sizes = allowed?.sizes.orEmpty()
            cpu.execute { if (!ended && sizes.isNotEmpty()) runCatching { openClassifier() } }
            gpu.execute {
                if (ended) return@execute
                val opened = runCatching { LeafDetector.create(activity.applicationContext, sizes, detector) }.getOrNull()
                detector = opened
                val thread = Process.myTid()
                cpu.execute { if (!ended) connect(opened, thread, allowed ?: LiveModels(sizes)) }
            }
        }

        private fun connect(opened: LeafDetector?, detectorThread: Int, server: LiveModels) {
            if (opened == null) {
                models = Models.NONE
                // An AR view without leaves says nothing that the 2D camera cannot say better.
                if (ar) onCameraError() else sample(null)
                return
            }
            val next = LiveFrameAnalyzer(
                opened,
                classifier,
                movement,
                this,
                ar,
                server.trackTemperature,
                tilt,
                aim,
                server.views,
            ) { headroom }
            val threads = intArrayOf(Process.myTid(), detectorThread)
            hints = runCatching {
                activity.getSystemService(PerformanceHintManager::class.java)?.createHintSession(threads, TARGET_WORK_NANOS)
            }.getOrNull()
            analyzer = next
            models = Models.READY
            meter.ready(SystemClock.elapsedRealtime())
            val work = LivePipeline(cpu, gpu, next, ar, { headroom })
            pipeline = work
            // The pass may have ended a moment ago, before there was a pipeline to stop.
            if (ended) work.stop()
        }

        /**
         * 2D, main thread. The images just stop when another app or an error takes the camera. A
         * frozen picture with an old hint would look like a scan that finds nothing.
         */
        suspend fun watchCamera() {
            val opened = SystemClock.elapsedRealtime()
            while (shown) {
                delay(WATCH_MS)
                val last = imageMs
                val limit = if (last == null) OPEN_MS else STALL_MS
                if (SystemClock.elapsedRealtime() - (last ?: opened) >= limit) return onCameraError()
            }
        }

        /** 2D, camera thread, for every video image. */
        override fun onImage(image: ImageProxy) {
            val crop = image.cropRect
            if (ended || crop.isEmpty) return
            val now = SystemClock.elapsedRealtime()
            imageMs = now
            val time = clock.video(image.imageInfo.timestamp, now)
            val rotation = image.imageInfo.rotationDegrees
            val planes = planes(image)
            val start = SystemClock.elapsedRealtimeNanos()
            movement.track(planes.y, crop.left, crop.top, crop.width(), crop.height(), rotation, time)
            meter.motion.addNanos(SystemClock.elapsedRealtimeNanos() - start)
            meter.image(now)
            val work = pipeline
            if (work == null) {
                if (now - sampledMs >= SAMPLE_MS) {
                    sampledMs = now
                    cpu.execute { if (!ended) sample(null) }
                }
            } else if (work.wantsFrame(now)) {
                size(crop, rotation)
                work.offer(planes, crop, rotation, time)
            }
        }

        /** 2D, main thread. */
        override fun onGravity(x: Float, y: Float, z: Float) = tilt.add(x, y, z, SystemClock.elapsedRealtime())

        /** 2D, main thread. */
        override fun onRotation(w: Float, x: Float, y: Float, z: Float) =
            aim.add(w, x, y, z, SystemClock.elapsedRealtime())

        private fun size(crop: Rect, rotation: Int) =
            if (rotation % 180 == 0) meter.size(crop.width(), crop.height()) else meter.size(crop.height(), crop.width())

        /** AR, render thread, once per camera image. */
        override fun wantsFrame(nowMs: Long): Boolean {
            meter.image(nowMs)
            return pipeline?.wantsFrame(nowMs) == true
        }

        /** AR, render thread. */
        override fun onImage(image: Image, crop: Rect, rotation: Int, timestampMs: Long, view: ArView) {
            size(crop, rotation)
            pipeline?.offer(image, crop, rotation, timestampMs, view)
        }

        override fun onProgress(progress: ArProgress) {
            directions = progress.covered.size
            main.execute { if (shown) onAr(progress) }
        }

        override fun onError(error: ArCameraError) {
            Log.w(TAG, "AR ended: $error")
            onCameraError()
        }

        override fun onFailed(error: Throwable) {
            Log.w(TAG, "The scan failed", error)
            onCameraError()
        }

        override fun onCameraError() = main.execute { if (shown) this@LiveScanController.onError() }

        /** CPU thread. */
        override fun onUpdate(frame: LiveFrame, still: Boolean, workNs: Long) {
            val now = SystemClock.elapsedRealtime()
            meter.update(now, frame, still)
            if (!still && workNs > 0) runCatching { hints?.reportActualWorkDuration(workNs) }
            main.execute { if (shown) show(frame) }
            if (now - sampledMs >= SAMPLE_MS) {
                sampledMs = now
                sample(frame)
            }
        }

        private fun show(frame: LiveFrame) {
            scene?.onFrame(frame)
            if (!ar) {
                focus(frame)
                takeStill(frame)
            }
            onFrame(frame)
        }

        private fun focus(frame: LiveFrame) {
            val waiting = frame.lockedId != null && frame.leaves.none { it.locked }
            if (waiting || stills.busy) return
            metering.target(frame.leaves, SystemClock.elapsedRealtime())?.let { camera.focus(it) }
        }

        /** Several leaves are too small in the video. One full-resolution photo may show them all. */
        private fun takeStill(frame: LiveFrame) {
            val now = SystemClock.elapsedRealtime()
            val work = pipeline
            if (work == null || !camera.canTakePhoto || !stills.due(frame, movement.steady(now), headroom, now)) return
            if (lowMemory()) {
                stills.off = true
                return
            }
            stills.asked(now)
            meter.stillAsked()
            camera.takePhoto(side) { image ->
                // Also when the memory is too short for one more picture.
                val job = runCatching { image?.use { decode(it, now) } }
                    .onFailure { Log.w(TAG, "Still not usable", it) }
                    .getOrNull()
                if (job != null) work.offer(job) else main.execute { stopStills() }
            }
        }

        private fun stopStills() {
            stills.off = true
            stills.settled(used = false)
        }

        /** Side thread. Reads the visible part of the photo and scales it for the detector. */
        private fun decode(image: ImageProxy, askedMs: Long): LivePipeline.StillJob? {
            val time = clock.photo(image.imageInfo.timestamp, askedMs, SystemClock.elapsedRealtime())
            val graph = analyzer?.config
            if (ended || time == null || graph == null) return null
            val buffer = image.planes[0].buffer
            val jpeg = ByteArray(buffer.remaining())
            buffer.get(jpeg)
            val picture = StillImage.decode(jpeg, image.cropRect, image.imageInfo.rotationDegrees) ?: return null
            meter.stillTaken(picture.width, picture.height)
            return LivePipeline.StillJob(picture, time, askedMs, DetectorStill.of(picture, graph))
        }

        /** CPU thread. */
        override fun onStill(used: Boolean, askedMs: Long) {
            if (used) meter.stillDone(askedMs, SystemClock.elapsedRealtime())
            main.execute { stills.settled(used) }
        }

        /** CPU thread. The readings behind it are taken on the side thread, some take many milliseconds. */
        private fun sample(frame: LiveFrame?) {
            side.execute { measure() }
            val light = movement.brightness?.let { Guidance.lightingHint(it) }
            val work = analyzer
            val sample = Sample(
                metrics = work?.snapshot(metrics()) ?: metrics(),
                visible = frame?.leaves?.size ?: 0,
                hint = light ?: frame?.hint,
                judging = work?.hasAqua == true,
                models = models,
            )
            main.execute { if (shown) onSample(sample) }
        }

        private fun measure() {
            if (ended) return
            val now = SystemClock.elapsedRealtime()
            headroom = thermal.at(now)
            if (now - measuredMs < MEMORY_MS) return
            measuredMs = now
            val pss = (Debug.getPss() / 1024).toInt()
            if (pss > 0) peakPssMb = maxOf(peakPssMb ?: 0, pss)
        }

        private fun metrics(): LiveSessionReport {
            val copy = pipeline?.copyTiming?.aggregate()
            return meter.fill(
                LiveSessionReport(
                    deviceModel = Build.MODEL,
                    elapsedMs = 0L,
                    frames = 0,
                    meanAnalysisMs = 0.0,
                    thermalStatus = power?.currentThermalStatus ?: 0,
                    arSectors = directions,
                    arRenderFps = scene?.fps?.toDouble(),
                    peakMemoryMb = peakPssMb,
                    convertMeanMs = copy?.meanMs,
                    convertP90Ms = copy?.p90Ms,
                    waitMs = pipeline?.waitTiming?.aggregate()?.meanMs,
                    thermalStart = thermal.first,
                    thermalEnd = thermal.latest,
                    xnnpackThreads = CpuThreadRule.choose(Runtime.getRuntime().availableProcessors()),
                ),
            )
        }

        /** Main thread. Images and results that are already on their way are dropped from here on. */
        fun end() {
            ended = true
            pipeline?.stop()
            scene?.close()
        }

        /** CPU thread, once, after the last update. */
        fun close(keep: Boolean): LiveReview? {
            runCatching { hints?.close() }
            val report = metrics()
            val work = analyzer
            // The last pass can stay reachable for a while. Its buffers should not.
            analyzer = null
            pipeline = null
            return when {
                !keep -> null
                work != null -> work.finish(report)
                report.frames > 0 -> LiveReview(report.copy(completed = true), LiveCandidates())
                else -> null
            }
        }
    }

    /** CPU thread. A classifier that is still the verified one stays open. */
    private fun openClassifier() {
        val context = activity.applicationContext
        val source = AquaModelManager.verifiedBundle(context)?.bundleSha256
        if (classifier != null && source == classifierSource) return
        classifier?.close()
        classifier = null
        classifierSource = source
        val opened = AquaClassifier.create(context) ?: return
        // The first run is several times slower than the next ones.
        val works = opened.classNames.toSet() == CANONICAL_ANALYSIS_CLASS_KEYS &&
            runCatching { opened.classify(1, 1) { width, height, into -> into.fill(0, 0, width * height) } }.isSuccess
        if (works) classifier = opened else opened.close()
    }

    private fun lowMemory(): Boolean {
        val memory = ActivityManager.MemoryInfo()
        activity.getSystemService(ActivityManager::class.java)?.getMemoryInfo(memory)
        return memory.lowMemory
    }

    private fun planes(image: ImageProxy): YuvPlanes {
        val (y, u, v) = image.planes.map { YuvPlane(it.buffer, it.rowStride, it.pixelStride) }
        return YuvPlanes(y, u, v)
    }

    private companion object {
        const val TAG = "LiveScan"
        const val SAMPLE_MS = 500L
        const val MEMORY_MS = 5_000L
        const val WATCH_MS = 1_000L

        /** A cold camera can take seconds. Once it runs, a photo in between costs less than one. */
        const val OPEN_MS = 10_000L
        const val STALL_MS = 4_000L

        /** Preparing and judging one image should leave most of the time between two updates free. */
        const val TARGET_WORK_NANOS = 25_000_000L

        fun worker(name: String): ExecutorService = ThreadPoolExecutor(
            1,
            1,
            0L,
            TimeUnit.MILLISECONDS,
            LinkedBlockingQueue(),
            { Thread(it, name) },
            ThreadPoolExecutor.DiscardPolicy(),
        )
    }
}
