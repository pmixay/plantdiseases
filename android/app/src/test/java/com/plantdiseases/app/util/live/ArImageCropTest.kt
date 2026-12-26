package com.plantdiseases.app.util.live

import android.app.Application
import android.graphics.Rect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class ArImageCropTest {
    private fun crop(vararg corners: Float) = ArImageCrop.of(corners, 1920, 1080)

    @Test
    fun aTallScreenShowsTheMiddleOfAWideImageTurnedByTheSensor() {
        // Top left of the view, top right, bottom left.
        val usual = checkNotNull(crop(0f, 980f, 0f, 100f, 1920f, 980f))
        assertEquals(90, usual.rotation)
        assertEquals(Rect(0, 100, 1920, 980), usual.rect)
        val flipped = checkNotNull(crop(1920f, 100f, 1920f, 980f, 0f, 100f))
        assertEquals(270, flipped.rotation)
        assertEquals(usual.rect, flipped.rect)
    }

    @Test
    fun aWideScreenNeedsNoTurnOrHalfATurn() {
        val rect = Rect(0, 100, 1920, 980)
        val upright = checkNotNull(crop(0f, 100f, 1920f, 100f, 0f, 980f))
        assertEquals(0, upright.rotation)
        assertEquals(rect, upright.rect)
        val upsideDown = checkNotNull(crop(1920f, 980f, 0f, 980f, 1920f, 100f))
        assertEquals(180, upsideDown.rotation)
        assertEquals(rect, upsideDown.rect)
    }

    @Test
    fun edgesStayInsideTheImageAndOnWholeChromaSamples() {
        val crop = checkNotNull(crop(-3f, 979.4f, -3f, 100.7f, 1923f, 979.4f))
        assertEquals(Rect(0, 100, 1920, 980), crop.rect)
        assertNull(crop(0f, 0f, 0f, 0f, 0f, 0f))
        assertNull(crop(Float.NaN, 0f, 0f, 0f, 0f, 0f))
    }

    @Test
    fun theDetectorGetsTheLargestImageUpToFullHdAndTheScreenTheSmallestTextureThatFillsIt() {
        val free = ArCameraStream(640, 480, 1920L * 1080)
        val hd = ArCameraStream(1280, 720, 1920L * 1080)
        val small = ArCameraStream(1920, 1080, 1280L * 720)
        val full = ArCameraStream(1920, 1080, 1920L * 1080)
        val large = ArCameraStream(1920, 1080, 3840L * 2160)
        val still = ArCameraStream(4000, 3000, 1920L * 1080)
        assertEquals(3, ArCameraStream.best(listOf(free, hd, small, full, large, still)))
        assertEquals(1, ArCameraStream.best(listOf(small, large)))
        assertEquals(1, ArCameraStream.best(listOf(free, hd)))
        assertNull(ArCameraStream.best(listOf(still)))
        assertNull(ArCameraStream.best(emptyList()))
    }
}
