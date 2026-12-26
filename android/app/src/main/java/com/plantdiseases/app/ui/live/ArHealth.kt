package com.plantdiseases.app.ui.live

/**
 * Notices an AR camera that never starts, stops, or shows a picture but gives no images. Written by
 * the render thread, read by the main thread, times in milliseconds.
 */
internal class ArHealth {
    @Volatile
    private var startedAt = 0L

    @Volatile
    private var firstFrame = 0L

    @Volatile
    private var lastFrame = 0L

    @Volatile
    private var frames = 0

    @Volatile
    private var tracked = false

    @Volatile
    private var imageWantedAt = 0L

    /** New camera pictures drawn per second since the first one. */
    val fps: Float?
        get() {
            val time = lastFrame - firstFrame
            return if (frames > 1 && time > 0) (frames - 1) * 1000f / time else null
        }

    fun start(now: Long) {
        startedAt = now
    }

    /** One new camera picture is on screen. */
    fun frame(now: Long, tracking: Boolean) {
        if (frames == 0) firstFrame = now
        lastFrame = now
        frames += 1
        if (tracking) tracked = true
    }

    fun imageWanted(now: Long) {
        if (imageWantedAt == 0L) imageWantedAt = now
    }

    /** The detector got its image, or no longer waits for one. */
    fun imageSettled() {
        imageWantedAt = 0L
    }

    /** What is wrong, or null. A scan that was tracking once is never given up for losing it. */
    fun problem(now: Long): ArCameraError? = when {
        frames == 0 -> ArCameraError.SESSION_UNAVAILABLE.takeIf { now - startedAt > START_MS }
        now - lastFrame > STALL_MS -> ArCameraError.SESSION_UPDATE_FAILED
        imageWantedAt != 0L && now - imageWantedAt > STALL_MS -> ArCameraError.CAMERA_IMAGE_UNAVAILABLE
        !tracked && now - firstFrame > TRACKING_MS -> ArCameraError.TRACKING_UNAVAILABLE
        else -> null
    }

    private companion object {
        const val START_MS = 10_000L
        const val STALL_MS = 4_000L
        const val TRACKING_MS = 10_000L
    }
}
