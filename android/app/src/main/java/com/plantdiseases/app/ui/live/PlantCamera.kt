package com.plantdiseases.app.ui.live

import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventCallback
import android.hardware.SensorManager
import android.util.Size
import androidx.activity.ComponentActivity
import androidx.camera.core.Camera
import androidx.camera.core.CameraInfo
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.UseCase
import androidx.camera.core.UseCaseGroup
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.core.view.doOnLayout
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.PhoneAim
import com.plantdiseases.app.util.live.PhoneTilt
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit

/**
 * CameraX for the 2D scan: the preview, the video images for the detector and, where the phone can
 * run three streams, full-resolution photos. All of them show the same part of the scene, the part
 * that is on screen. While it is open, it also says how the phone is held. Main thread only.
 */
internal class PlantCamera(private val activity: ComponentActivity, private val view: PreviewView) {
    interface Listener {
        /** Camera thread, for every video image. It closes after the call. */
        fun onImage(image: ImageProxy)

        /** Main thread. See [PhoneTilt.add]. A phone without this sensor never calls it. */
        fun onGravity(x: Float, y: Float, z: Float)

        /** Main thread. See [PhoneAim.add]. A phone without this sensor never calls it. */
        fun onRotation(w: Float, x: Float, y: Float, z: Float)

        /** Any thread. The camera did not open, or an image could not be used. */
        fun onCameraError()
    }

    private var session = 0
    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var video: ImageAnalysis? = null
    private var photo: ImageCapture? = null
    private var bound = emptyList<UseCase>()
    private val sensors = activity.getSystemService(SensorManager::class.java)
    private val readers = mutableListOf<SensorEventCallback>()

    val canTakePhoto get() = photo != null
    val hasTorch get() = camera?.cameraInfo?.hasFlashUnit() == true

    fun open(executor: Executor, listener: Listener) {
        val current = ++session
        readSensors(listener)
        view.doOnLayout {
            if (current != session) return@doOnLayout
            val future = ProcessCameraProvider.getInstance(activity)
            val opened = Runnable {
                if (current != session) return@Runnable
                try {
                    bind(future.get(), executor, listener)
                } catch (_: Exception) {
                    listener.onCameraError()
                }
            }
            future.addListener(opened, ContextCompat.getMainExecutor(activity))
        }
    }

    private fun readSensors(listener: Listener) {
        read(Sensor.TYPE_GRAVITY, SensorManager.SENSOR_DELAY_UI) { (x, y, z) -> listener.onGravity(x, y, z) }
        // Without the compass, which jumps beside metal and speakers. North does not matter here.
        val turn = FloatArray(4)
        read(Sensor.TYPE_GAME_ROTATION_VECTOR, SensorManager.SENSOR_DELAY_GAME) { values ->
            SensorManager.getQuaternionFromVector(turn, values)
            listener.onRotation(turn[0], turn[1], turn[2], turn[3])
        }
    }

    private fun read(type: Int, period: Int, onValues: (FloatArray) -> Unit) {
        val sensor = sensors?.getDefaultSensor(type) ?: return
        val reader = object : SensorEventCallback() {
            override fun onSensorChanged(event: SensorEvent) = onValues(event.values)
        }
        readers += reader
        sensors.registerListener(reader, sensor, period)
    }

    private fun bind(cameras: ProcessCameraProvider, executor: Executor, listener: Listener) {
        provider = cameras
        val preview = Preview.Builder().setResolutionSelector(sizes(VIDEO_SIZE)).build()
        preview.setSurfaceProvider(view.surfaceProvider)
        // No preview stabilization: it delays every picture, cuts the view and rules out a third stream.
        val analysis = ImageAnalysis.Builder()
            .setResolutionSelector(sizes(VIDEO_SIZE))
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_YUV_420_888)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
        analysis.setAnalyzer(executor) { image ->
            image.use {
                try {
                    listener.onImage(it)
                } catch (_: Exception) {
                    listener.onCameraError()
                }
            }
        }
        video = analysis
        // Where the law asks for a shutter sound, a photo the person did not ask for is out of place.
        val capture = if (CameraInfo.mustPlayShutterSound()) {
            null
        } else {
            ImageCapture.Builder()
                .setResolutionSelector(sizes(PHOTO_SIZE))
                .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                .build()
        }
        if (capture != null && attachWithPhotos(cameras, preview, analysis, capture)) {
            photo = capture
        } else {
            attach(cameras, listOf(preview, analysis))
        }
        // Continuous autofocus is the normal mode. Drop what an earlier session may have left.
        camera?.cameraControl?.cancelFocusAndMetering()
    }

    /** False when this phone cannot run three streams together, or gains nothing from it. */
    private fun attachWithPhotos(
        cameras: ProcessCameraProvider,
        preview: Preview,
        analysis: ImageAnalysis,
        capture: ImageCapture,
    ): Boolean {
        val useful = try {
            attach(cameras, listOf(preview, analysis, capture))
            sharper(capture, analysis)
        } catch (_: IllegalArgumentException) {
            false
        }
        if (!useful) cameras.unbind(preview, analysis, capture)
        return useful
    }

    private fun attach(cameras: ProcessCameraProvider, useCases: List<UseCase>) {
        val group = UseCaseGroup.Builder().setViewPort(checkNotNull(view.viewPort))
        for (useCase in useCases) group.addUseCase(useCase)
        bound = useCases
        camera = cameras.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA, group.build())
    }

    /** Some phones offer no photo size between the video and the full sensor. */
    private fun sharper(photo: ImageCapture, video: ImageAnalysis): Boolean {
        val fine = photo.resolutionInfo?.resolution ?: return false
        val plain = video.resolutionInfo?.resolution ?: return false
        return minOf(fine.width, fine.height) * 4 >= minOf(plain.width, plain.height) * 5
    }

    private fun sizes(wanted: Size) = ResolutionSelector.Builder()
        .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
        .setResolutionStrategy(
            ResolutionStrategy(wanted, ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER),
        )
        .build()

    fun focus(leaf: Box): Unit = focus(leaf.centerX * view.width, leaf.centerY * view.height)

    /** Focus and exposure on a place in the view, in pixels, for two seconds. */
    fun focus(x: Float, y: Float) {
        val current = camera ?: return
        val point = view.meteringPointFactory.createPoint(x, y)
        val action = FocusMeteringAction.Builder(point, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE)
            .setAutoCancelDuration(2, TimeUnit.SECONDS)
            .build()
        if (current.cameraInfo.isFocusMeteringSupported(action)) current.cameraControl.startFocusAndMetering(action)
    }

    fun torch(on: Boolean) {
        if (hasTorch) camera?.cameraControl?.enableTorch(on)
    }

    /** The new zoom, or null when the camera has none to change. */
    fun zoomBy(factor: Float): Float? {
        val current = camera ?: return null
        val zoom = current.cameraInfo.zoomState.value ?: return null
        val most = zoom.maxZoomRatio.coerceAtMost(MAX_ZOOM).coerceAtLeast(zoom.minZoomRatio)
        val ratio = (zoom.zoomRatio * factor).coerceIn(zoom.minZoomRatio, most)
        current.cameraControl.setZoomRatio(ratio)
        return ratio
    }

    /** One silent photo in memory. [done] runs on [executor], must close the image, and gets null on failure. */
    fun takePhoto(executor: Executor, done: (ImageProxy?) -> Unit) {
        photo?.takePicture(
            executor,
            object : ImageCapture.OnImageCapturedCallback() {
                override fun onCaptureSuccess(image: ImageProxy) = done(image)

                override fun onError(exception: ImageCaptureException) = done(null)
            },
        )
    }

    fun close() {
        session++
        for (reader in readers) sensors?.unregisterListener(reader)
        readers.clear()
        video?.clearAnalyzer()
        if (bound.isNotEmpty()) provider?.let { cameras -> bound.forEach { cameras.unbind(it) } }
        bound = emptyList()
        video = null
        photo = null
        camera = null
        provider = null
    }

    private companion object {
        val VIDEO_SIZE = Size(1920, 1440)

        /**
         * Eight megapixels, the most that Android guarantees next to a video stream of this size.
         * With a larger photo CameraX would lower the video, and most leaves are taken from that.
         */
        val PHOTO_SIZE = Size(3264, 2448)

        /** Beyond this the picture shakes too much to aim. */
        const val MAX_ZOOM = 5f
    }
}
