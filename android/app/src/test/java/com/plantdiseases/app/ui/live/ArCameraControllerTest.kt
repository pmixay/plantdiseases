package com.plantdiseases.app.ui.live

import android.view.Surface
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
}
