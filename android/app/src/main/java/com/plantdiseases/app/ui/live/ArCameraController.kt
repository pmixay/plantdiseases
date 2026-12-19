package com.plantdiseases.app.ui.live

import android.graphics.Bitmap
import android.graphics.ImageFormat
import android.graphics.Matrix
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
import com.google.ar.core.Plane
import com.google.ar.core.Point
import com.google.ar.core.TrackingState
import com.plantdiseases.app.util.live.ArCoreSessionController
import com.plantdiseases.app.util.live.ArDepthSnapshot
import com.plantdiseases.app.util.live.ArPlantAnchor
import com.plantdiseases.app.util.live.ArWorldPoint
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred

/** The callback takes ownership of the upright bitmap. Native buffers stay on the AR thread. */
data class ArCameraFrame(
    val timestampMs: Long,
    val bitmap: Bitmap,
    val cameraPosition: ArWorldPoint?,
    val anchor: ArPlantAnchor?,
    val anchorRequested: Boolean,
    val depth: ArDepthSnapshot? = null,
)

enum class ArCameraError {
    SESSION_UNAVAILABLE,
    EGL_UNAVAILABLE,
    CAMERA_IMAGE_UNAVAILABLE,
    IMAGE_DECODE_FAILED,
    SESSION_UPDATE_FAILED,
}

/**
 * Opt-in ARCore CPU camera path. CameraX must be stopped before this starts.
 * ARCore owns the camera. A tiny offscreen EGL context supplies the required
 * external camera texture while CPU frames are read through acquireCameraImage.
 */
class ArCameraController(
    private val session: ArCoreSessionController,
    private val onFrame: (ArCameraFrame) -> Unit,
    private val onError: (ArCameraError) -> Unit = {},
) : AutoCloseable {
    val released = CompletableDeferred<Unit>()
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
    private val anchorRequested = AtomicBoolean(false)
    private var unavailableImages = 0
    private var lastArTimestamp = Long.MIN_VALUE
    private var duplicateTimestamps = 0
    private var stoppedSignalled = false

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

    /** Queues one exact viewport-centre hit-test for the next tracked frame. */
    fun requestAnchor() {
        if (!closed) anchorRequested.set(true)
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
                    onError(ArCameraError.SESSION_UNAVAILABLE)
                    running = false
                    return
                }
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
            val request = anchorRequested.getAndSet(false)
            if (request) updateAnchor(current)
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
                val bitmap = ArCameraImageConverter.decode(
                    image,
                    displayRotation,
                    viewportWidth,
                    viewportHeight,
                    sensorOrientationDegrees,
                )
                if (bitmap == null) {
                    onError(ArCameraError.IMAGE_DECODE_FAILED)
                } else {
                    val position = if (tracking) worldPoint(current.camera.pose) else null
                    val visibleAnchor = if (tracking) plantAnchor else null
                    val frameRotation = ArCameraImageConverter.orientationDegrees(
                        displayRotation,
                        image.width,
                        image.height,
                        viewportWidth,
                        viewportHeight,
                        sensorOrientationDegrees,
                    )
                    onFrame(
                        ArCameraFrame(
                            SystemClock.elapsedRealtime(),
                            bitmap,
                            position,
                            visibleAnchor,
                            request,
                            if (tracking && visibleAnchor != null) ArDepthSnapshot.capture(current, frameRotation) else null,
                        )
                    )
                }
            } finally {
                image.close()
            }
            scheduleNext()
        }
    }

    private fun updateAnchor(frame: com.google.ar.core.Frame) {
        if (latestAnchor != null) return
        if (frame.camera.trackingState != TrackingState.TRACKING) return
        if (viewportWidth <= 0 || viewportHeight <= 0) return
        val hit = runCatching {
            frame.hitTest(viewportWidth / 2f, viewportHeight / 2f).firstOrNull { result ->
                result.trackable is Plane || result.trackable is Point
            }
        }.getOrNull() ?: return
        val newAnchor = runCatching { hit.createAnchor() }.getOrNull() ?: return
        val point = worldPoint(newAnchor.pose)
        if (point == null) {
            newAnchor.detach()
            return
        }
        latestAnchor?.detach()
        latestAnchor = newAnchor
        plantAnchor = ArPlantAnchor(point)
    }

    private fun refreshAnchor(tracking: Boolean) {
        val native = latestAnchor ?: return
        if (!tracking || native.trackingState != TrackingState.TRACKING) {
            plantAnchor = null
            if (native.trackingState == TrackingState.STOPPED && !stoppedSignalled) {
                stoppedSignalled = true
                onError(ArCameraError.SESSION_UPDATE_FAILED)
            }
            return
        }
        worldPoint(native.pose)?.let { plantAnchor = ArPlantAnchor(it) }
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
        private const val MAX_TRANSIENT_MISSES = 10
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
    fun decode(
        image: Image,
        rotation: Int,
        viewportWidth: Int = image.width,
        viewportHeight: Int = image.height,
        sensorOrientationDegrees: Int? = null,
    ): Bitmap? {
        val pixels = toArgb(image) ?: return null
        val decoded = Bitmap.createBitmap(pixels, image.width, image.height, Bitmap.Config.ARGB_8888)
        val degrees = orientationDegrees(
            rotation,
            image.width,
            image.height,
            viewportWidth,
            viewportHeight,
            sensorOrientationDegrees,
        )
        if (degrees == 0f) return decoded
        val rotated = runCatching {
            Bitmap.createBitmap(
                decoded,
                0,
                0,
                decoded.width,
                decoded.height,
                Matrix().apply { postRotate(degrees) },
                true,
            )
        }.getOrNull()
        if (rotated !== decoded) decoded.recycle()
        return rotated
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

    private fun toArgb(image: Image): IntArray? {
        if (image.format != ImageFormat.YUV_420_888 || image.width <= 0 || image.height <= 0 || image.planes.size < 3) return null
        val width = image.width
        val height = image.height
        val planes = image.planes
        val result = IntArray(width * height)
        val y = planes[0]
        val u = planes[1]
        val v = planes[2]
        val luma = y.buffer
        val cb = u.buffer
        val cr = v.buffer
        for (row in 0 until height) {
            for (column in 0 until width) {
                val yIndex = luma.position() + row * y.rowStride + column * y.pixelStride
                val uIndex = cb.position() + (row / 2) * u.rowStride + (column / 2) * u.pixelStride
                val vIndex = cr.position() + (row / 2) * v.rowStride + (column / 2) * v.pixelStride
                if (yIndex >= luma.limit() || uIndex >= cb.limit() || vIndex >= cr.limit()) return null
                result[row * width + column] = yuvToArgb(
                    luma.get(yIndex).toInt() and 0xff,
                    cb.get(uIndex).toInt() and 0xff,
                    cr.get(vIndex).toInt() and 0xff,
                )
            }
        }
        return result
    }

    private fun displayDegrees(rotation: Int): Int = when (rotation) {
        Surface.ROTATION_90 -> 90
        Surface.ROTATION_180 -> 180
        Surface.ROTATION_270 -> 270
        else -> 0
    }
}
