package com.plantdiseases.app.ui.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ArHealthTest {
    private val health = ArHealth().apply { start(1_000L) }

    private fun frames(from: Long, until: Long, tracking: Boolean) {
        for (now in from..until step 40L) health.frame(now, tracking)
    }

    @Test
    fun aCameraThatNeverStartsIsReported() {
        assertNull(health.problem(9_000L))
        assertEquals(ArCameraError.SESSION_UNAVAILABLE, health.problem(12_000L))
        assertNull(health.fps)
    }

    @Test
    fun aFrozenPictureIsReported() {
        frames(2_000L, 6_000L, true)
        assertNull(health.problem(7_000L))
        assertEquals(ArCameraError.SESSION_UPDATE_FAILED, health.problem(10_100L))
    }

    @Test
    fun aPictureWithoutImagesForTheDetectorIsReported() {
        frames(2_000L, 6_000L, true)
        health.imageWanted(2_500L)
        health.imageWanted(6_000L)
        assertEquals(ArCameraError.CAMERA_IMAGE_UNAVAILABLE, health.problem(6_600L))
        health.imageSettled()
        assertNull(health.problem(6_600L))
    }

    @Test
    fun onlyAScanThatNeverTrackedIsGivenUp() {
        frames(2_000L, 13_000L, false)
        assertEquals(ArCameraError.TRACKING_UNAVAILABLE, health.problem(13_000L))
        health.frame(13_040L, true)
        frames(13_080L, 60_000L, false)
        assertNull(health.problem(60_000L))
    }

    @Test
    fun framesPerSecondCountNewPictures() {
        frames(2_000L, 6_000L, true)
        assertEquals(25f, checkNotNull(health.fps), 0.01f)
    }
}
