package com.plantdiseases.app.ui.live

import android.view.Surface
import com.plantdiseases.app.util.live.AnchorPoint
import com.plantdiseases.app.util.live.UprightRgba
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ArCameraControllerTest {
    @Test
    fun portraitViewportRotatesLandscapeCpuImage() {
        assertEquals(90f, ArCameraImageConverter.rotationDegrees(Surface.ROTATION_0, 640, 480, 1080, 1920))
    }

    @Test
    fun matchingLandscapeImageDoesNotRotateForQuarterDisplay() {
        assertEquals(0f, ArCameraImageConverter.rotationDegrees(Surface.ROTATION_90, 640, 480, 1920, 1080))
    }

    @Test
    fun upsideDownDisplayKeepsMatchingAspectRotation() {
        assertEquals(180f, ArCameraImageConverter.rotationDegrees(Surface.ROTATION_180, 640, 480, 1920, 1080))
    }

    @Test
    fun sensorOrientationWinsOverViewportShapeInReversePortraitAndLandscape() {
        assertEquals(270f, ArCameraImageConverter.orientationDegrees(Surface.ROTATION_180, 640, 480, 1080, 1920, 90))
        assertEquals(180f, ArCameraImageConverter.orientationDegrees(Surface.ROTATION_90, 640, 480, 1920, 1080, 270))
    }

    @Test
    fun neutralYuvIsOpaqueNeutralArgb() {
        assertEquals(0xff828282.toInt(), ArCameraImageConverter.yuvToArgb(128, 128, 128))
    }

    @Test
    fun chromaChannelsChangeExpectedArgbComponents() {
        val red = ArCameraImageConverter.yuvToArgb(180, 90, 240)
        val green = red shr 8 and 255
        assertTrue(green < (red shr 16 and 255))
    }

    /** The anchor is searched where the leaves are in the upright picture, but ARCore reads the camera's own. */
    @Test
    fun aPointOfTheUprightPictureLeadsBackToTheCameraPixelItShows() {
        val width = 4
        val height = 3
        val camera = ByteBuffer.allocate(width * height * 4)
        for (pixel in 0 until width * height) camera.putInt(pixel * 4, (pixel shl 24) or 0xff)
        for (degrees in listOf(0, 90, 180, 270)) {
            val upright = UprightRgba().convert(camera, width * 4, 0, 0, width, height, degrees)
            val columns = if (degrees % 180 == 0) width else height
            val rows = width * height / columns
            for (index in upright.indices) {
                val point = AnchorPoint((index % columns + 0.5f) / columns, (index / columns + 0.5f) / rows)
                val (x, y) = ArCameraImageConverter.sensorPixel(point, width, height, degrees)
                assertEquals("$degrees degrees, $index", upright[index] shr 16 and 255, y.toInt() * width + x.toInt())
            }
        }
    }
}
