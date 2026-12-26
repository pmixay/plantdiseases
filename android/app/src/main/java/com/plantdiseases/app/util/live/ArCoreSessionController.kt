package com.plantdiseases.app.util.live

import android.app.Activity
import android.content.Context
import com.google.ar.core.Anchor
import com.google.ar.core.ArCoreApk
import com.google.ar.core.CameraConfig
import com.google.ar.core.CameraConfigFilter
import com.google.ar.core.Config
import com.google.ar.core.Frame
import com.google.ar.core.Pose
import com.google.ar.core.Session
import com.google.ar.core.exceptions.UnavailableDeviceNotCompatibleException
import java.util.EnumSet
import java.util.concurrent.atomic.AtomicReference

enum class ArCoreSupport {
    SUPPORTED,
    NEEDS_INSTALL,
    TRANSIENT,
    UNSUPPORTED,
}

enum class ArCoreStartResult {
    /** ARCore is installed and current. The session itself opens later, off the main thread. */
    STARTED,
    NEEDS_INSTALL,
    TRANSIENT,
    UNSUPPORTED,
    FAILED,
}

/** Capability query that never prompts or creates a camera session. */
object ArCoreCapability {
    fun check(context: Context): ArCoreSupport = try {
        when (ArCoreApk.getInstance().checkAvailability(context)) {
            ArCoreApk.Availability.SUPPORTED_INSTALLED -> ArCoreSupport.SUPPORTED
            ArCoreApk.Availability.SUPPORTED_NOT_INSTALLED,
            ArCoreApk.Availability.SUPPORTED_APK_TOO_OLD -> ArCoreSupport.NEEDS_INSTALL
            ArCoreApk.Availability.UNKNOWN_CHECKING,
            ArCoreApk.Availability.UNKNOWN_TIMED_OUT,
            ArCoreApk.Availability.UNKNOWN_ERROR -> ArCoreSupport.TRANSIENT
            ArCoreApk.Availability.UNSUPPORTED_DEVICE_NOT_CAPABLE -> ArCoreSupport.UNSUPPORTED
        }
    } catch (_: Exception) {
        ArCoreSupport.TRANSIENT
    }
}

/** One of the picture sizes ARCore offers: the image the detector reads and the texture on screen. */
internal data class ArCameraStream(val imageWidth: Int, val imageHeight: Int, val texturePixels: Long) {
    private val imagePixels = imageWidth.toLong() * imageHeight

    companion object {
        private const val FULL_HD = 1920L * 1080

        /**
         * ARCore uses a 640x480 image itself, so that size is free, and any other size costs one more
         * camera stream. But a leaf photo needs 160 pixels across. On a tall screen that is over half
         * of the visible width at 640x480, a quarter at 1280x720 and less than a fifth at 1920x1080.
         * One more stream is needed either way, so take the largest up to 1920x1080. The texture only
         * has to fill the screen: a larger one costs memory traffic on every frame.
         */
        fun best(streams: List<ArCameraStream>): Int? = streams.indices
            .filter { streams[it].imagePixels in 1L..FULL_HD }
            .maxWithOrNull(
                compareBy(
                    { streams[it].imagePixels },
                    { minOf(streams[it].texturePixels, FULL_HD) },
                    { -streams[it].texturePixels },
                ),
            )
    }
}

/**
 * Owns one ARCore session. [start] belongs to the main thread, because it can show the install
 * screen. After that the object belongs to one AR scene: the scene opens, resumes, pauses and closes
 * it on its own thread, and calls the frame functions on the render thread only while the session is
 * resumed. CameraX must have let go of the camera before.
 */
class ArCoreSessionController(
    private val activity: Activity,
) : AutoCloseable {
    private val session = AtomicReference<Session?>()

    @Volatile
    private var resumed = false

    @Volatile
    private var closed = false

    /**
     * Checks for Google Play Services for AR and offers to install it. Pass true when the person has
     * just chosen AR. After [ArCoreStartResult.NEEDS_INSTALL] the activity pauses. On the return call
     * this again with false, which fails instead of asking a second time.
     */
    fun start(userRequestedInstall: Boolean = false): ArCoreStartResult {
        when (ArCoreCapability.check(activity)) {
            ArCoreSupport.UNSUPPORTED -> return ArCoreStartResult.UNSUPPORTED
            ArCoreSupport.TRANSIENT -> return ArCoreStartResult.TRANSIENT
            ArCoreSupport.SUPPORTED, ArCoreSupport.NEEDS_INSTALL -> Unit
        }
        return try {
            when (ArCoreApk.getInstance().requestInstall(activity, userRequestedInstall)) {
                ArCoreApk.InstallStatus.INSTALLED -> ArCoreStartResult.STARTED
                ArCoreApk.InstallStatus.INSTALL_REQUESTED -> ArCoreStartResult.NEEDS_INSTALL
            }
        } catch (_: UnavailableDeviceNotCompatibleException) {
            ArCoreStartResult.UNSUPPORTED
        } catch (_: Exception) {
            ArCoreStartResult.FAILED
        }
    }

    /** Creates and configures the session. Takes long enough to be kept off the main thread. */
    internal fun open(): Boolean {
        if (closed || session.get() != null) return !closed
        val created = try {
            Session(activity)
        } catch (_: Exception) {
            return false
        }
        try {
            selectCamera(created)
            created.configure(settings(created))
        } catch (_: Exception) {
            created.close()
            return false
        }
        session.set(created)
        if (closed) close()
        return !closed
    }

    /** Only what the scan uses. Everything else would take processor time from the detector. */
    private fun settings(created: Session) = Config(created).apply {
        // The render thread sleeps until the next camera picture, so each one is drawn exactly once.
        updateMode = Config.UpdateMode.BLOCKING
        // Leaves are close, and on most phones ARCore would otherwise use a fixed focus.
        focusMode = Config.FocusMode.AUTO
        depthMode = Config.DepthMode.DISABLED
        // The planes would be the table and the wall behind the plant.
        planeFindingMode = Config.PlaneFindingMode.DISABLED
        lightEstimationMode = Config.LightEstimationMode.DISABLED
        instantPlacementMode = Config.InstantPlacementMode.DISABLED
    }

    private fun selectCamera(created: Session) {
        val filter = CameraConfigFilter(created)
        filter.setFacingDirection(CameraConfig.FacingDirection.BACK)
        filter.setTargetFps(EnumSet.of(CameraConfig.TargetFps.TARGET_FPS_30))
        filter.setDepthSensorUsage(EnumSet.of(CameraConfig.DepthSensorUsage.DO_NOT_USE))
        filter.setStereoCameraUsage(EnumSet.of(CameraConfig.StereoCameraUsage.DO_NOT_USE))
        val cameras = created.getSupportedCameraConfigs(filter)
        val streams = cameras.map {
            val image = it.imageSize
            val texture = it.textureSize
            ArCameraStream(image.width, image.height, texture.width.toLong() * texture.height)
        }
        ArCameraStream.best(streams)?.let { created.setCameraConfig(cameras[it]) }
    }

    /** False when the camera is not free yet, for example while CameraX is still closing it. */
    internal fun resume(): Boolean {
        val current = session.get() ?: return false
        return try {
            current.resume()
            resumed = true
            true
        } catch (_: Exception) {
            false
        }
    }

    /** Gives the camera back. */
    internal fun pause() {
        if (!resumed) return
        resumed = false
        runCatching { session.get()?.pause() }
    }

    /** Render thread: waits for the next camera picture and puts it into the camera texture. */
    internal fun update(): Frame = active().update()

    /** Render thread, once for every new GL context. */
    internal fun setCameraTexture(name: Int) = active().setCameraTextureName(name)

    internal fun setDisplayGeometry(rotation: Int, width: Int, height: Int) =
        active().setDisplayGeometry(rotation, width, height)

    /** Null when ARCore cannot hold the place now, for example because it has just lost tracking. */
    internal fun anchorAt(point: ArWorldPoint): Anchor? = try {
        active().createAnchor(Pose.makeTranslation(point.x, point.y, point.z))
    } catch (_: Exception) {
        null
    }

    private fun active(): Session = checkNotNull(session.get()) { "The AR session is closed" }

    /** Frees ARCore's native memory. This can take seconds, so not on the main thread once open. */
    override fun close() {
        closed = true
        pause()
        runCatching { session.getAndSet(null)?.close() }
    }
}
