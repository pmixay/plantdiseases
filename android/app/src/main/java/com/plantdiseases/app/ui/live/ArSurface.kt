package com.plantdiseases.app.ui.live

import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLSurfaceView
import androidx.core.view.isVisible
import com.google.ar.core.Coordinates2d
import com.google.ar.core.Frame
import com.plantdiseases.app.R
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import javax.microedition.khronos.egl.EGL10
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.egl.EGLContext
import javax.microedition.khronos.egl.EGLDisplay
import javax.microedition.khronos.opengles.GL10

/**
 * The renderer of one GLSurfaceView. A view takes a renderer only once, but every AR pass is a new
 * [ArScene], so the renderer stays with the view and the scenes change. Without a scene, or before
 * its first picture, the view is black.
 */
internal class ArSurface private constructor(private val view: GLSurfaceView) : GLSurfaceView.Renderer {
    @Volatile
    private var scene: ArScene? = null

    // Render thread only. The context is new after every pause, and with it the texture.
    private var background: CameraBackground? = null
    private var contexts = 0
    private var width = 0
    private var height = 0

    /** Main thread. */
    fun show(next: ArScene) {
        scene = next
        view.onResume()
        view.isVisible = true
    }

    /**
     * Main thread. Does nothing when a newer scene has taken over. Waits for the frame being drawn,
     * then frees the GL context.
     */
    fun hide(old: ArScene) {
        if (scene !== old) return
        scene = null
        view.isVisible = false
        view.onPause()
    }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        contexts++
        background = runCatching { CameraBackground() }.getOrNull()
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        this.width = width
        this.height = height
    }

    override fun onDrawFrame(gl: GL10?) {
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        scene?.draw(background, contexts, width, height)
    }

    companion object {
        /** Main thread. The first call also gives the view its renderer, which needs one before it is shown. */
        fun of(view: GLSurfaceView): ArSurface =
            view.getTag(R.id.ar_surface) as? ArSurface ?: ArSurface(view).also { surface ->
                view.setTag(R.id.ar_surface, surface)
                // The factory makes the context, but the config is still picked for this version.
                view.setEGLContextClientVersion(2)
                view.setEGLContextFactory(UrgentContext)
                // Only the flat camera picture is drawn, so no depth buffer.
                view.setEGLConfigChooser(false)
                view.setRenderer(surface)
            }
    }
}

/**
 * The detector runs on the same GPU for tens of milliseconds at a time. Where the driver supports
 * it, ask that the few commands of a camera frame go first.
 */
private object UrgentContext : GLSurfaceView.EGLContextFactory {
    private const val CLIENT_VERSION = 0x3098
    private const val PRIORITY_LEVEL = 0x3100
    private const val PRIORITY_HIGH = 0x3101
    private const val PRIORITY_EXTENSION = "EGL_IMG_context_priority"

    override fun createContext(egl: EGL10, display: EGLDisplay, eglConfig: EGLConfig): EGLContext {
        val extensions = egl.eglQueryString(display, EGL10.EGL_EXTENSIONS).orEmpty()
        if (PRIORITY_EXTENSION in extensions) {
            val attributes = intArrayOf(CLIENT_VERSION, 2, PRIORITY_LEVEL, PRIORITY_HIGH, EGL10.EGL_NONE)
            val urgent = egl.eglCreateContext(display, eglConfig, EGL10.EGL_NO_CONTEXT, attributes)
            if (urgent != EGL10.EGL_NO_CONTEXT) return urgent
        }
        return egl.eglCreateContext(display, eglConfig, EGL10.EGL_NO_CONTEXT, intArrayOf(CLIENT_VERSION, 2, EGL10.EGL_NONE))
    }

    override fun destroyContext(egl: EGL10, display: EGLDisplay, context: EGLContext) {
        egl.eglDestroyContext(display, context)
    }
}

/** ARCore's camera texture and the rectangle that shows it. Belongs to one GL context, render thread only. */
internal class CameraBackground {
    val texture: Int
    private val program: Int
    private val position: Int
    private val coordinate: Int
    private val corners = buffer().apply {
        put(CORNERS)
        rewind()
    }
    private val mapped = buffer()
    private val scratch = FloatArray(CORNERS.size)

    init {
        val names = IntArray(1)
        GLES20.glGenTextures(1, names, 0)
        texture = names[0]
        check(texture != 0) { "No camera texture" }
        val target = GLES11Ext.GL_TEXTURE_EXTERNAL_OES
        GLES20.glBindTexture(target, texture)
        GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(target, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, compile(GLES20.GL_VERTEX_SHADER, VERTEX))
        GLES20.glAttachShader(program, compile(GLES20.GL_FRAGMENT_SHADER, FRAGMENT))
        GLES20.glLinkProgram(program)
        val linked = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0)
        check(linked[0] == GLES20.GL_TRUE) { "The camera shader does not link" }
        position = GLES20.glGetAttribLocation(program, "aPosition")
        coordinate = GLES20.glGetAttribLocation(program, "aCoordinate")
    }

    /** Which part of the texture fills the view. Only changes with the view's size or rotation. */
    fun map(frame: Frame) {
        frame.transformCoordinates2d(
            Coordinates2d.OPENGL_NORMALIZED_DEVICE_COORDINATES,
            CORNERS,
            Coordinates2d.TEXTURE_NORMALIZED,
            scratch,
        )
        mapped.rewind()
        mapped.put(scratch)
        mapped.rewind()
    }

    /** ARCore draws with this context too, so every state this needs is set again. */
    fun draw(width: Int, height: Int) {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        GLES20.glViewport(0, 0, width, height)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDisable(GLES20.GL_SCISSOR_TEST)
        GLES20.glDisable(GLES20.GL_BLEND)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glVertexAttribPointer(position, 2, GLES20.GL_FLOAT, false, 0, corners)
        GLES20.glVertexAttribPointer(coordinate, 2, GLES20.GL_FLOAT, false, 0, mapped)
        GLES20.glEnableVertexAttribArray(position)
        GLES20.glEnableVertexAttribArray(coordinate)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(position)
        GLES20.glDisableVertexAttribArray(coordinate)
    }

    private fun compile(type: Int, source: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, source)
        GLES20.glCompileShader(shader)
        val compiled = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, compiled, 0)
        check(compiled[0] == GLES20.GL_TRUE) { "The camera shader does not compile" }
        return shader
    }

    private companion object {
        val CORNERS = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)

        const val VERTEX = """
            attribute vec4 aPosition;
            attribute vec2 aCoordinate;
            varying vec2 vCoordinate;
            void main() {
              gl_Position = aPosition;
              vCoordinate = aCoordinate;
            }
        """

        const val FRAGMENT = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            uniform samplerExternalOES uCamera;
            varying vec2 vCoordinate;
            void main() {
              gl_FragColor = texture2D(uCamera, vCoordinate);
            }
        """

        fun buffer(): FloatBuffer = ByteBuffer.allocateDirect(CORNERS.size * Float.SIZE_BYTES)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
    }
}
