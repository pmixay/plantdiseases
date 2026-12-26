package com.plantdiseases.app.ui.live

import android.app.Activity
import android.graphics.Rect
import android.media.Image
import android.opengl.GLSurfaceView
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import com.google.ar.core.Anchor
import com.google.ar.core.Camera
import com.google.ar.core.Frame
import com.google.ar.core.Point
import com.google.ar.core.Pose
import com.google.ar.core.TrackingState
import com.google.ar.core.exceptions.CameraNotAvailableException
import com.google.ar.core.exceptions.NotYetAvailableException
import com.plantdiseases.app.util.live.ArCameraView
import com.plantdiseases.app.util.live.ArCentring
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArDepthSnapshot
import com.plantdiseases.app.util.live.ArImageCrop
import com.plantdiseases.app.util.live.ArLeafMap
import com.plantdiseases.app.util.live.ArPlant
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.ArScanGuide
import com.plantdiseases.app.util.live.ArSighting
import com.plantdiseases.app.util.live.ArSpot
import com.plantdiseases.app.util.live.ArView
import com.plantdiseases.app.util.live.ArViewHistory
import com.plantdiseases.app.util.live.ArWorldPoint
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.BoxMotion
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.VisibleLeaf
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred

/** Why AR ended by itself. The answer is always the same: go on in 2D. */
internal enum class ArCameraError {
    SESSION_UNAVAILABLE,
    EGL_UNAVAILABLE,
    CAMERA_IMAGE_UNAVAILABLE,
    SESSION_UPDATE_FAILED,
    TRACKING_UNAVAILABLE,
}

/**
 * The AR camera of one pass. The camera picture goes straight from ARCore's texture to the screen at
 * the camera's rate, and nothing on the render thread waits for the detector. The detector gets a CPU
 * image only when it asks for one, after the picture was drawn.
 *
 * Three threads work here. The render thread owns the running session and the camera frames. The
 * "ar-session" thread opens and closes the session, which takes seconds. The main thread owns the
 * leaf map and calls every function that says so. They meet in immutable snapshots, so none of them
 * waits for another, except that closing lets the frame being drawn finish.
 *
 * The scene shows and hides [view] itself. Nobody else may call its onPause, onResume or setRenderer.
 * CameraX must have been unbound before [start]. The scene closes [session].
 */
internal class ArScene(
    activity: Activity,
    view: GLSurfaceView,
    private val session: ArCoreSessionController,
    private val host: Host,
) : BoxMotion,
    AutoCloseable {
    interface Host {
        /** Render thread, once per camera frame. */
        fun wantsFrame(nowMs: Long): Boolean

        /**
         * Render thread. [image] closes after the call, so copy what is needed and return, and never
         * wait for the main thread, which may be waiting for this frame. [crop] is the part of the
         * image on screen and must not be changed, [rotation] turns it upright, clockwise.
         */
        fun onImage(image: Image, crop: Rect, rotation: Int, timestampMs: Long, view: ArView)

        /** Render thread, only when something changed. */
        fun onProgress(progress: ArProgress)

        /** Any thread, at most once. The scene is closing itself already, so just go on in 2D. */
        fun onError(error: ArCameraError)
    }

    /** Done when the camera is free again. */
    val released = CompletableDeferred<Unit>()

    /** New camera pictures drawn per second so far, for the report. Any thread. */
    val fps: Float? get() = health.fps

    private val surface = ArSurface.of(view)
    private val display = activity.display
    private val main = Handler(Looper.getMainLooper())
    private val sessionThread = Executors.newSingleThreadExecutor { Thread(it, "ar-session") }
    private val ended = AtomicBoolean()
    private val recentreAsked = AtomicBoolean()
    private val health = ArHealth()
    private val views = ArViewHistory()

    // Main thread only.
    private val map = ArLeafMap(views)

    // Written by the main thread, read by the render thread.
    @Volatile
    private var sighting: ArSighting? = null

    // Written by the render thread, read by the main thread.
    @Volatile
    private var plant: ArPlant? = null

    /** Held while a frame uses the session. After [live] is false under it, no frame does. */
    private val gate = Any()
    private var live = false

    // Everything below belongs to the render thread, inside the gate.
    private var context = 0
    private var rotation = -1
    private var viewWidth = 0
    private var viewHeight = 0
    private var crop: ArImageCrop? = null
    private var cameraTime = 0L
    private var failures = 0
    private var anchor: Anchor? = null
    private var anchorHolds = false
    private var plants = 0
    private var circles = 0
    private var lastProgress: ArProgress? = null
    private val projection = FloatArray(16)
    private val centring = ArCentring()
    private val guide = ArScanGuide()

    private val watchdog = object : Runnable {
        override fun run() {
            if (ended.get()) return
            val problem = health.problem(SystemClock.elapsedRealtime())
            if (problem != null) fail(problem) else main.postDelayed(this, WATCH_MS)
        }
    }

    /** Main thread, once. The view is black until the first camera picture. */
    fun start() {
        if (ended.get()) return
        health.start(SystemClock.elapsedRealtime())
        surface.show(this)
        main.postDelayed(watchdog, WATCH_MS)
        sessionThread.execute {
            val open = openCamera()
            synchronized(gate) {
                live = open && !ended.get()
            }
            if (!open) fail(ArCameraError.SESSION_UNAVAILABLE)
        }
    }

    private fun openCamera(): Boolean {
        if (ended.get() || !session.open()) return false
        repeat(RESUME_TRIES) {
            if (ended.get()) return false
            if (session.resume()) return true
            // CameraX closes the camera a moment after it was unbound.
            SystemClock.sleep(RESUME_WAIT_MS)
        }
        return false
    }

    /** Main thread, for every detector result: feeds the automatic centre, the motion and the marks. */
    fun onFrame(frame: LiveFrame) {
        map.settle(plant)
        val leaves = frame.leaves
        for (leaf in leaves) map.see(leaf.id, leaf.box, leaf.seenMs, leaf.world, leaf.collected && !leaf.partial)
        map.show(leaves.mapTo(HashSet<Int>()) { it.id }, frame.timestampMs)
        val newest = leaves.maxOfOrNull { it.seenMs } ?: return
        sighting = ArSighting(
            newest,
            leaves.filter { it.seenMs == newest }
                .sortedByDescending { it.box.width * it.box.height }
                .take(MAX_SPOTS)
                .map { ArSighting.Leaf(it.box, map.place(it.id) ?: it.world) },
        )
    }

    /** Any thread. Sets the centre from what is in view now and starts the directions again. */
    fun recentre() {
        recentreAsked.set(true)
    }

    /** Main thread. */
    override fun project(leaf: VisibleLeaf): Box? {
        map.settle(plant)
        return map.project(leaf.id, leaf.box, leaf.seenMs, leaf.world)
    }

    /**
     * Main thread. View places (0..1) of collected leaves. A leaf that has a box on screen is left
     * out, because the box carries the check mark itself.
     */
    fun marks(): List<Pair<Float, Float>> {
        map.settle(plant)
        return map.marks()
    }

    /**
     * Main thread. Safe to call twice, and before [start]. The frame being drawn is finished first, so
     * the host may get its last image or progress while this runs.
     */
    override fun close() {
        if (ended.compareAndSet(false, true)) release()
    }

    private fun fail(error: ArCameraError) {
        if (!ended.compareAndSet(false, true)) return
        release()
        host.onError(error)
    }

    private fun release() {
        main.removeCallbacks(watchdog)
        sessionThread.execute(::closeSession)
        sessionThread.shutdown()
        if (Looper.myLooper() == Looper.getMainLooper()) surface.hide(this) else main.post { surface.hide(this) }
    }

    /** On the session thread, after a start that may still be running there. */
    private fun closeSession() {
        try {
            synchronized(gate) {
                live = false
                runCatching { anchor?.detach() }
                anchor = null
            }
            session.pause()
        } finally {
            // The camera is free now. Freeing ARCore's memory takes seconds more.
            released.complete(Unit)
            session.close()
        }
    }

    /** Render thread. Draws the newest camera picture, or nothing. */
    fun draw(background: CameraBackground?, contextNumber: Int, width: Int, height: Int) {
        // Without this check the closing thread could wait for the gate for many frames.
        if (ended.get()) return
        synchronized(gate) {
            if (live) drawLive(background, contextNumber, width, height)
        }
    }

    private fun drawLive(background: CameraBackground?, contextNumber: Int, width: Int, height: Int) {
        if (background == null) {
            fail(ArCameraError.EGL_UNAVAILABLE)
            return
        }
        try {
            render(background, contextNumber, width, height)
            failures = 0
        } catch (_: CameraNotAvailableException) {
            fail(ArCameraError.SESSION_UPDATE_FAILED)
        } catch (_: Exception) {
            if (++failures >= MAX_FAILURES) fail(ArCameraError.SESSION_UPDATE_FAILED)
        }
    }

    private fun render(background: CameraBackground, contextNumber: Int, width: Int, height: Int) {
        if (contextNumber != context) {
            session.setCameraTexture(background.texture)
            context = contextNumber
            crop = null
        }
        val turn = display?.rotation ?: Surface.ROTATION_0
        if (turn != rotation || width != viewWidth || height != viewHeight) {
            session.setDisplayGeometry(turn, width, height)
            rotation = turn
            viewWidth = width
            viewHeight = height
            crop = null
        }
        val frame = session.update()
        // Zero until the camera's first picture. The texture could still hold an older one.
        if (frame.timestamp == 0L) return
        if (crop == null || frame.hasDisplayGeometryChanged()) {
            background.map(frame)
            crop = ArImageCrop.of(frame)
        }
        background.draw(width, height)
        if (frame.timestamp == cameraTime) return
        cameraTime = frame.timestamp
        advance(frame, SystemClock.elapsedRealtime())
    }

    /** The part that needs a new camera picture. The picture itself is already drawn. */
    private fun advance(frame: Frame, now: Long) {
        val camera = frame.camera
        val view = if (camera.trackingState == TrackingState.TRACKING) capture(camera, now) else null
        if (view != null) views.add(view) else views.lost()
        health.frame(now, view != null)
        followAnchor()
        val seen = sighting?.takeIf { now - it.timestampMs <= FRESH_MS }
        val due = centring.due(now, view != null && seen != null, plant != null)
        val asked = recentreAsked.get()
        if (view != null && (due || asked)) centre(frame, view, seen, now, asked)
        // An anchor can pause for a moment while the camera is tracking. That is lost tracking too.
        val cameraPlace = view?.position?.takeIf { plant == null || anchorHolds }
        val progress = guide.observe(plant?.centre, cameraPlace, seen != null)
        if (progress != lastProgress) {
            lastProgress = progress
            host.onProgress(progress)
        }
        offerImage(frame, view, cameraPlace, now)
    }

    private fun capture(camera: Camera, now: Long): ArCameraView? {
        camera.getProjectionMatrix(projection, 0, NEAR_METERS, FAR_METERS)
        val pose = FloatArray(16)
        camera.displayOrientedPose.toMatrix(pose, 0)
        return ArCameraView.of(now, pose, projection)
    }

    private fun followAnchor() {
        val current = anchor ?: return
        val state = current.trackingState
        anchorHolds = state == TrackingState.TRACKING
        if (anchorHolds) {
            val centre = worldPoint(current.pose)
            val known = plant
            if (known != null && centre.finite && centre.distanceTo(known.centre) > MOVED_METERS) {
                plant = ArPlant(known.id, centre)
            }
        } else if (state == TrackingState.STOPPED) {
            // It never comes back. The leaves in view give a new one.
            current.detach()
            anchor = null
            plant = null
            centring.restart()
        }
    }

    private fun centre(frame: Frame, view: ArCameraView, seen: ArSighting?, now: Long, asked: Boolean) {
        var spots = seen?.let { spots(frame, view, it) }.orEmpty()
        if (asked && spots.isEmpty()) {
            // Nothing is found yet, but the person points at the plant and asks.
            spots = listOf(ArSpot(0.5f, 0.5f, measure(frame, view, 0.5f, 0.5f), DEFAULT_METERS))
        }
        val point = centring.choose(now, view, spots, asked) ?: return
        val old = plant
        if (!asked && old != null && point.distanceTo(old.centre) < ArCentring.MIN_MOVE_METERS) return
        val next = session.anchorAt(point) ?: return
        anchor?.detach()
        anchor = next
        anchorHolds = true
        plant = ArPlant(++plants, point)
        if (asked) {
            recentreAsked.set(false)
            guide.reset()
            circles++
        }
    }

    private fun spots(frame: Frame, view: ArCameraView, seen: ArSighting): List<ArSpot> {
        val from = views.at(seen.timestampMs) ?: return emptyList()
        return seen.leaves.mapNotNull { leaf ->
            val guess = from.distanceFor(leaf.box, ArCentring.LEAF_METERS).coerceIn(MIN_GUESS_METERS, MAX_GUESS_METERS)
            val place = leaf.place ?: from.point(leaf.box.centerX, leaf.box.centerY, guess)
            view.follow(leaf.box, from, place)?.let { box ->
                val u = box.centerX
                val v = box.centerY
                val measured = leaf.place?.let(view::depth)?.takeIf { it in MIN_METERS..MAX_METERS } ?: measure(frame, view, u, v)
                ArSpot(u, v, measured, guess)
            }
        }
    }

    /** The distance of the nearest feature point about a finger's width around a place in the view. */
    private fun measure(frame: Frame, view: ArCameraView, u: Float, v: Float): Float? =
        frame.hitTest(u * viewWidth, v * viewHeight)
            .firstOrNull { it.trackable is Point }
            ?.let { view.depth(worldPoint(it.hitPose)) }
            ?.takeIf { it in MIN_METERS..MAX_METERS }

    private fun offerImage(frame: Frame, view: ArCameraView?, cameraPlace: ArWorldPoint?, now: Long) {
        if (!host.wantsFrame(now)) {
            health.imageSettled()
            return
        }
        health.imageWanted(now)
        val area = crop ?: return
        val image = try {
            frame.acquireCameraImage()
        } catch (_: NotYetAvailableException) {
            // Normal for some frames after the start and now and then later. The next one will do.
            return
        }
        image.use {
            val depth = view?.let { seen -> ArDepthSnapshot.capture(frame, seen) }
            host.onImage(it, area.rect, area.rotation, now, ArView(guide.pose(plant?.centre, cameraPlace), depth, circles))
        }
        health.imageSettled()
    }

    private fun worldPoint(pose: Pose) = ArWorldPoint(pose.tx(), pose.ty(), pose.tz())

    private companion object {
        const val WATCH_MS = 1_000L
        const val RESUME_TRIES = 8
        const val RESUME_WAIT_MS = 250L
        const val MAX_FAILURES = 5
        const val MAX_SPOTS = 8

        /**
         * How old the newest detector image may be to count as leaves in view. Its age includes the
         * detector's own time, so a slow phone needs more than one update here.
         */
        const val FRESH_MS = 1_200L
        const val NEAR_METERS = 0.05f
        const val FAR_METERS = 20f
        const val MOVED_METERS = 0.001f
        const val MIN_METERS = 0.15f
        const val MAX_METERS = 3f
        const val DEFAULT_METERS = 0.5f
        const val MIN_GUESS_METERS = 0.25f
        const val MAX_GUESS_METERS = 1f
    }
}
