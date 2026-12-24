package com.plantdiseases.app.util.live

import android.app.Activity
import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import com.google.ar.core.ArCoreApk
import com.google.ar.core.CameraConfig
import com.google.ar.core.CameraConfigFilter
import com.google.ar.core.Config
import com.google.ar.core.Session
import java.util.EnumSet

enum class ArCoreSupport {
    SUPPORTED,
    NEEDS_INSTALL,
    TRANSIENT,
    UNSUPPORTED,
}

enum class ArCoreStartResult {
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

/**
 * Owns the ARCore session of a walk around the plant. ARCore and CameraX cannot share the camera:
 * the session may be created while CameraX still runs, but [resume] needs the camera free.
 */
class ArCoreSessionController(
    private val activity: Activity,
) : AutoCloseable {
    @Volatile
    private var session: Session? = null

    @Volatile
    private var resumed = false

    val isCreated: Boolean
        get() = session != null

    fun start(userRequestedInstall: Boolean = false): ArCoreStartResult {
        if (session != null) return ArCoreStartResult.STARTED
        return try {
            when (ArCoreApk.getInstance().requestInstall(activity, userRequestedInstall)) {
                ArCoreApk.InstallStatus.INSTALLED -> {
                    val created = Session(activity)
                    try {
                        selectCamera(created)
                        val config = Config(created).apply {
                            focusMode = Config.FocusMode.AUTO
                            lightEstimationMode = Config.LightEstimationMode.DISABLED
                            // EIS needs per-frame 3D coordinate transforms. Both the overlay
                            // and depth projection currently use the unwarped CPU image.
                            updateMode = Config.UpdateMode.LATEST_CAMERA_IMAGE
                            if (created.isDepthModeSupported(Config.DepthMode.AUTOMATIC)) {
                                depthMode = Config.DepthMode.AUTOMATIC
                            }
                        }
                        created.configure(config)
                        session = created
                        ArCoreStartResult.STARTED
                    } catch (error: Exception) {
                        created.close()
                        throw error
                    }
                }
                ArCoreApk.InstallStatus.INSTALL_REQUESTED -> ArCoreStartResult.NEEDS_INSTALL
            }
        } catch (_: SecurityException) {
            ArCoreStartResult.UNSUPPORTED
        } catch (_: Exception) {
            ArCoreStartResult.FAILED
        }
    }

    private fun selectCamera(created: Session) {
        // No depth sensor requirement. Check automatic depth support after camera selection.
        val filter = CameraConfigFilter(created)
        filter.setFacingDirection(CameraConfig.FacingDirection.BACK)
        filter.setTargetFps(EnumSet.of(CameraConfig.TargetFps.TARGET_FPS_30))
        val cameras = created.getSupportedCameraConfigs(filter)
        val sizes = cameras.map {
            val image = it.imageSize
            val texture = it.textureSize
            ArStreamSize(image.width, image.height, texture.width.toLong() * texture.height)
        }
        ArStreamSize.best(sizes)?.let { created.setCameraConfig(cameras[it]) }
    }

    fun resume(): Boolean {
        val current = session ?: return false
        return try {
            current.resume()
            resumed = true
            true
        } catch (_: Exception) {
            resumed = false
            false
        }
    }

    fun pause() {
        if (!resumed) return
        session?.runCatching { pause() }
        resumed = false
    }

    fun update(): com.google.ar.core.Frame? =
        if (resumed) runCatching { session?.update() }.getOrNull() else null

    /** The phone's light. ARCore owns the camera, so it can only be switched through the session. */
    fun setTorch(on: Boolean): Boolean = session?.let {
        runCatching {
            it.configure(it.config.apply { flashMode = if (on) Config.FlashMode.TORCH else Config.FlashMode.OFF })
            true
        }.getOrDefault(false)
    } ?: false

    /** Binds the camera texture used by Session.update on the AR render thread. */
    fun setCameraTextureName(textureName: Int): Boolean =
        session?.let {
            runCatching {
                it.setCameraTextureName(textureName)
                true
            }.getOrDefault(false)
        } ?: false

    fun setDisplayGeometry(rotation: Int, width: Int, height: Int): Boolean =
        session?.let {
            runCatching {
                it.setDisplayGeometry(rotation, width, height)
                true
            }.getOrDefault(false)
        } ?: false

    /** Sensor orientation for the AR camera, used to make CPU frames upright. */
    fun cameraSensorOrientationDegrees(): Int? = runCatching {
        val cameraId = session?.cameraConfig?.cameraId ?: return null
        val manager = activity.getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return null
        manager.getCameraCharacteristics(cameraId).get(CameraCharacteristics.SENSOR_ORIENTATION)
    }.getOrNull()

    override fun close() {
        resumed = false
        session?.close()
        session = null
    }
}
