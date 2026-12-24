package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.graphics.ImageFormat
import android.media.Image
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.view.Surface
import com.google.ar.core.Anchor
import com.google.ar.core.Coordinates2d
import com.google.ar.core.DepthPoint
import com.google.ar.core.Frame
import com.google.ar.core.Plane
import com.google.ar.core.Point
import com.google.ar.core.TrackingState
import com.plantdiseases.app.util.live.AnchorPoint
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArDepthSnapshot
import com.plantdiseases.app.util.live.ArPlantAnchor
import com.plantdiseases.app.util.live.ArWorldPoint
import com.plantdiseases.app.util.live.UprightYuv
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred

/** The callback takes ownership of the upright bitmap. Native buffers stay on the AR thread. */
internal data class ArCameraFrame(
    val timestampMs: Long,
    val bitmap: Bitmap,
    val cameraPosition: ArWorldPoint?,
    val anchor: ArPlantAnchor?,
    /** ARCore knows where the camera is. */
    val tracking: Boolean,
    /** The plant has its place in space, also while [anchor] is null because tracking is lost. */
    val anchored: Boolean,
    val depth: ArDepthSnapshot? = null,
    // Valid only until the consumer indicates it can take another frame.
    val pixels: IntArray? = null,
)

internal enum class ArCameraError {
    SESSION_UNAVAILABLE,
    EGL_UNAVAILABLE,
    CAMERA_IMAGE_UNAVAILABLE,
    IMAGE_DECODE_FAILED,
    SESSION_UPDATE_FAILED,
}

/**
 * The camera of a walk around the plant. CameraX must be stopped before this starts.
 * ARCore owns the camera. A tiny offscreen EGL context supplies the required
 * external camera texture while CPU frames are read through acquireCameraImage.
 */
internal class ArCameraController(
    private val session: ArCoreSessionController,
    private val onFrame: (ArCameraFrame) -> Unit,
    private val onError: (ArCameraError) -> Unit = {},
    private val ready: () -> Boolean = { true },
) : AutoCloseable {
    val released = CompletableDeferred<Unit>()
    private val converter = UprightYuv()
    private val thread = HandlerThread("plant-ar-camera")
    private var handler: Handler? = null
    private var gl: OffscreenGl? = null
    private var viewportWidth = 0
    private var viewportHeight = 0
    private var displayRotation = Surface.ROTATION_0

    @Volatile
    private var running = false

    @Volatile
    private var closed = false
    private var latestAnchor: Anchor? = null
    private var plantAnchor: ArPlantAnchor? = null
    private var framePeriodMs = 100L
    private var startedSession = false
    private var sensorOrientationDegrees: Int? = null
    private val wanted = AtomicReference<AnchorPoint?>()
    private var unavailableImages = 0
    private var lastArTimestamp = Long.MIN_VALUE
    private var duplicateTimestamps = 0

    /** Starts session updates and requests at most [fps] CPU frames per second. */
    @Synchronized
    fun start(width: Int, height: Int, rotation: Int = Surface.ROTATION_0, fps: Int = 10): Boolean {
        if (closed || width <= 0 || height <= 0) return false
        viewportWidth = width
        viewportHeight = height
        displayRotation = normalizeRotation(rotation)
        framePeriodMs = (1000L / fps.coerceIn(1, 15)).coerceAtLeast(1L)
        if (!session.isCreated) {
            onError(ArCameraError.SESSION_UNAVAILABLE)
            return false
        }
        if (!thread.isAlive) {
            thread.start()
            handler = Handler(thread.looper)
        }
        running = true
        handler?.removeCallbacks(poll)
        handler?.post(poll)
        return true
    }

    fun setViewport(width: Int, height: Int, rotation: Int) {
        if (width <= 0 || height <= 0 || closed) return
        // Keep display geometry, CPU rotation and depth calibration atomic for a frame.
        handler?.post {
            viewportWidth = width
            viewportHeight = height
            displayRotation = normalizeRotation(rotation)
        }
    }

    /** Looks for a surface at [point] of the upright picture in the next tracked frame. */
    fun anchorAt(point: AnchorPoint) {
        wanted.set(point)
    }

    /** Frees the camera while the screen is covered. The session keeps the anchor and the map of the room. */
    fun pause() {
        running = false
        handler?.removeCallbacks(poll)
        handler?.post {
            unavailableImages = 0
            duplicateTimestamps = 0
            if (closed || !startedSession) return@post
            startedSession = false
            session.pause()
        }
    }

    fun resume() {
        if (closed || handler == null) return
        running = true
        handler?.removeCallbacks(poll)
        handler?.post(poll)
    }

    /** Configuring a session blocks for a moment, so it happens between two frames. */
    fun setTorch(on: Boolean) {
        handler?.post { if (!closed) session.setTorch(on) }
    }

    private val poll = object : Runnable {
        override fun run() {
            if (!running || closed) return
            try {
                nextImage()
            } catch (_: Exception) {
                running = false
                onError(ArCameraError.SESSION_UPDATE_FAILED)
            }
        }

        private fun nextImage() {
            if (gl == null) {
                gl = runCatching { OffscreenGl.create() }.getOrNull()
                if (gl == null) {
                    onError(ArCameraError.EGL_UNAVAILABLE)
                    running = false
                    session.pause()
                    return
                }
                if (!session.setCameraTextureName(gl!!.textureName)) {
                    onError(ArCameraError.EGL_UNAVAILABLE)
                    running = false
                    session.pause()
                    return
                }
                sensorOrientationDegrees = session.cameraSensorOrientationDegrees()
            }
            if (!startedSession) {
                if (!session.resume()) {
                    // CameraX, or the app the user came back from, may still be closing the camera.
                    if (++unavailableImages >= MAX_TRANSIENT_MISSES) {
                        running = false
                        onError(ArCameraError.SESSION_UNAVAILABLE)
                    }
                    scheduleNext()
                    return
                }
                unavailableImages = 0
                startedSession = true
            }
            check(session.setDisplayGeometry(displayRotation, viewportWidth, viewportHeight))
            val current = session.update()
            if (current == null) {
                if (++unavailableImages >= MAX_TRANSIENT_MISSES) {
                    unavailableImages = 0
                    onError(ArCameraError.SESSION_UPDATE_FAILED)
                }
                scheduleNext()
                return
            }
            if (current.timestamp == lastArTimestamp) {
                if (++duplicateTimestamps >= MAX_TRANSIENT_MISSES) {
                    duplicateTimestamps = 0
                    onError(ArCameraError.SESSION_UPDATE_FAILED)
                }
                scheduleNext()
                return
            }
            lastArTimestamp = current.timestamp
            duplicateTimestamps = 0
            val tracking = current.camera.trackingState == TrackingState.TRACKING
            refreshAnchor(tracking)
            if (!ready()) {
                scheduleNext()
                return
            }
            val image = runCatching { current.acquireCameraImage() }.getOrNull()
            if (image == null) {
                if (++unavailableImages >= MAX_TRANSIENT_MISSES) {
                    unavailableImages = 0
                    onError(ArCameraError.CAMERA_IMAGE_UNAVAILABLE)
                }
                scheduleNext()
                return
            }
            try {
                unavailableImages = 0
                val frameRotation = ArCameraImageConverter.orientationDegrees(
                    displayRotation,
                    image.width,
                    image.height,
                    viewportWidth,
                    viewportHeight,
                    sensorOrientationDegrees,
                )
                if (tracking) placeAnchor(current, image, frameRotation.toInt())
                val pixels = ArCameraImageConverter.decode(image, converter, frameRotation.toInt())
                if (pixels == null) {
                    onError(ArCameraError.IMAGE_DECODE_FAILED)
                } else {
                    val swap = frameRotation == 90f || frameRotation == 270f
                    val bitmap = Bitmap.createBitmap(
                        pixels,
                        if (swap) image.height else image.width,
                        if (swap) image.width else image.height,
                        Bitmap.Config.ARGB_8888,
                    )
                    val position = if (tracking) worldPoint(current.camera.pose) else null
                    val visibleAnchor = if (tracking) plantAnchor else null
                    onFrame(
                        ArCameraFrame(
                            SystemClock.elapsedRealtime(),
                            bitmap,
                            position,
                            visibleAnchor,
                            tracking,
                            latestAnchor != null,
                            if (tracking && visibleAnchor != null) ArDepthSnapshot.capture(current, frameRotation) else null,
                            pixels,
                        )
                    )
                }
            } finally {
                image.close()
            }
            scheduleNext()
        }
    }

    private fun placeAnchor(frame: Frame, image: Image, degrees: Int) {
        val point = wanted.getAndSet(null) ?: return
        if (latestAnchor != null) return
        val view = FloatArray(2)
        val pixel = ArCameraImageConverter.sensorPixel(point, image.width, image.height, degrees)
        val hit = runCatching {
            frame.transformCoordinates2d(Coordinates2d.IMAGE_PIXELS, pixel, Coordinates2d.VIEW, view)
            frame.hitTest(view[0], view[1]).firstOrNull { result ->
                result.trackable is Plane || result.trackable is Point || result.trackable is DepthPoint
            }
        }.getOrNull() ?: return
        val placed = runCatching { hit.createAnchor() }.getOrNull() ?: return
        val position = worldPoint(placed.pose)
        if (position == null) {
            placed.detach()
            return
        }
        latestAnchor = placed
        plantAnchor = ArPlantAnchor(position)
    }

    private fun refreshAnchor(tracking: Boolean) {
        val native = latestAnchor ?: return
        if (native.trackingState == TrackingState.STOPPED) {
            // ARCore never brings a stopped anchor back. Look for the plant again.
            runCatching { native.detach() }
            latestAnchor = null
            plantAnchor = null
        } else if (!tracking || native.trackingState != TrackingState.TRACKING) {
            plantAnchor = null
        } else {
            worldPoint(native.pose)?.let { plantAnchor = ArPlantAnchor(it) }
        }
    }

    private fun scheduleNext() {
        if (running && !closed) handler?.postDelayed(poll, framePeriodMs)
    }

    @Synchronized
    override fun close() {
        if (closed) return
        closed = true
        running = false
        handler?.removeCallbacksAndMessages(null)
        val cleanup = Runnable {
            try {
                session.pause()
                runCatching { latestAnchor?.detach() }
                latestAnchor = null
                plantAnchor = null
                runCatching { gl?.release() }
                gl = null
                runCatching { session.close() }
            } finally {
                released.complete(Unit)
                thread.quitSafely()
            }
        }
        if (thread.isAlive && handler != null) handler?.post(cleanup) else cleanup.run()
        handler = null
    }

    private fun worldPoint(pose: com.google.ar.core.Pose): ArWorldPoint? {
        val translation = pose.translation
        return ArWorldPoint(translation[0], translation[1], translation[2]).takeIf { it.finite }
    }

    private fun normalizeRotation(rotation: Int): Int = when (rotation) {
        Surface.ROTATION_0, Surface.ROTATION_90, Surface.ROTATION_180, Surface.ROTATION_270 -> rotation
        90 -> Surface.ROTATION_90
        180 -> Surface.ROTATION_180
        270 -> Surface.ROTATION_270
        else -> Surface.ROTATION_0
    }

    companion object {
        /** A camera that has just opened gives no picture for a while. */
        private const val MAX_TRANSIENT_MISSES = 30
    }
}

private class OffscreenGl private constructor(
    private val display: EGLDisplay,
    private val context: EGLContext,
    private val surface: EGLSurface,
    val textureName: Int,
) {
    fun release() {
        GLES20.glDeleteTextures(1, intArrayOf(textureName), 0)
        EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        EGL14.eglDestroySurface(display, surface)
        EGL14.eglDestroyContext(display, context)
        EGL14.eglTerminate(display)
    }

    companion object {
        fun create(): OffscreenGl? {
            val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            if (display == EGL14.EGL_NO_DISPLAY) return null
            val version = IntArray(2)
            if (!EGL14.eglInitialize(display, version, 0, version, 1)) return null
            var context: EGLContext? = null
            var surface: EGLSurface? = null
            fun fail(): OffscreenGl? {
                EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                if (surface != null && surface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, surface)
                if (context != null && context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
                EGL14.eglTerminate(display)
                return null
            }
            val attribs = intArrayOf(
                EGL14.EGL_RENDERABLE_TYPE,
                EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_SURFACE_TYPE,
                EGL14.EGL_PBUFFER_BIT,
                EGL14.EGL_RED_SIZE,
                8,
                EGL14.EGL_GREEN_SIZE,
                8,
                EGL14.EGL_BLUE_SIZE,
                8,
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val count = IntArray(1)
            if (!EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, count, 0) || count[0] == 0) return fail()
            context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
            if (context == null || context == EGL14.EGL_NO_CONTEXT) return fail()
            surface = EGL14.eglCreatePbufferSurface(display, configs[0], intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
            if (surface == null || surface == EGL14.EGL_NO_SURFACE || !EGL14.eglMakeCurrent(display, surface, surface, context)) return fail()
            val texture = IntArray(1)
            GLES20.glGenTextures(1, texture, 0)
            if (texture[0] == 0) return fail()
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture[0])
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            return OffscreenGl(display, context, surface, texture[0])
        }
    }
}

/** Converts a YUV_420_888 image without retaining the native Image. */
internal object ArCameraImageConverter {
    fun decode(image: Image, converter: UprightYuv, degrees: Int): IntArray? {
        val planes = image.planes
        if (image.format != ImageFormat.YUV_420_888 || image.width <= 0 || image.height <= 0 || planes.size < 3) return null
        val chroma = (image.width + 1) / 2
        return try {
            planes[0].let { converter.y.bind(it.buffer, it.rowStride, it.pixelStride, image.width) }
            planes[1].let { converter.u.bind(it.buffer, it.rowStride, it.pixelStride, chroma) }
            planes[2].let { converter.v.bind(it.buffer, it.rowStride, it.pixelStride, chroma) }
            converter.convert(image.width, image.height, degrees)
        } finally {
            converter.y.release()
            converter.u.release()
            converter.v.release()
        }
    }

    /** The pixel of the unrotated CPU image that shows [point] of the upright picture. */
    internal fun sensorPixel(point: AnchorPoint, width: Int, height: Int, degrees: Int): FloatArray {
        val (x, y) = when (degrees) {
            90 -> point.y to 1f - point.x
            180 -> 1f - point.x to 1f - point.y
            270 -> 1f - point.y to point.x
            else -> point.x to point.y
        }
        return floatArrayOf(x * width, y * height)
    }

    internal fun rotationDegrees(
        rotation: Int,
        imageWidth: Int,
        imageHeight: Int,
        viewportWidth: Int,
        viewportHeight: Int,
    ): Float {
        val sourceLandscape = imageWidth >= imageHeight
        val viewportLandscape = viewportWidth >= viewportHeight
        val swap = sourceLandscape != viewportLandscape
        return when (rotation) {
            Surface.ROTATION_90 -> if (swap) 90f else 0f
            Surface.ROTATION_180 -> if (swap) 90f else 180f
            Surface.ROTATION_270 -> if (swap) 270f else 0f
            else -> if (swap) 90f else 0f
        }
    }

    internal fun orientationDegrees(
        rotation: Int,
        imageWidth: Int,
        imageHeight: Int,
        viewportWidth: Int,
        viewportHeight: Int,
        sensorOrientationDegrees: Int?,
    ): Float = sensorOrientationDegrees?.let {
        ((it - displayDegrees(rotation) + 360) % 360).toFloat()
    } ?: rotationDegrees(rotation, imageWidth, imageHeight, viewportWidth, viewportHeight)

    internal fun yuvToArgb(y: Int, u: Int, v: Int): Int {
        val c = (y - 16).coerceAtLeast(0)
        val d = u - 128
        val e = v - 128
        val red = ((298 * c + 409 * e + 128) shr 8).coerceIn(0, 255)
        val green = ((298 * c - 100 * d - 208 * e + 128) shr 8).coerceIn(0, 255)
        val blue = ((298 * c + 516 * d + 128) shr 8).coerceIn(0, 255)
        return (0xff shl 24) or (red shl 16) or (green shl 8) or blue
    }

    private fun displayDegrees(rotation: Int): Int = when (rotation) {
        Surface.ROTATION_90 -> 90
        Surface.ROTATION_180 -> 180
        Surface.ROTATION_270 -> 270
        else -> 0
    }
}
