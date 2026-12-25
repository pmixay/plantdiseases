package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.tan

class PhoneAimTest {
    /** Upright in portrait, looking level, then turned to the left by [yaw] degrees. */
    private fun view(yaw: Double, zoom: Float = 1f): PhoneView {
        // A quarter turn about X stands the phone up. The turn about the vertical comes on top.
        val half = PI / 4
        val turn = yaw * PI / 360
        val w = cos(turn) * cos(half)
        val x = cos(turn) * sin(half)
        val y = sin(turn) * sin(half)
        val z = sin(turn) * cos(half)
        return PhoneView(w.toFloat(), x.toFloat(), y.toFloat(), z.toFloat(), zoom)
    }

    /** A leaf in the picture of a phone whose long side sees 65 degrees, [degrees] to the right of the middle. */
    private fun leaf(degrees: Double, aspect: Float = 0.5f, zoom: Float = 1f, up: Float = 0f): Box {
        val across = tan(degrees * PI / 180) / (2 * tan(32.5 * PI / 180) * aspect) * zoom
        val x = 0.5f + across.toFloat()
        return Box(x - 0.05f, 0.45f - up, x + 0.05f, 0.55f - up)
    }

    @Test
    fun turningThePhoneOnTheSpotIsNotAnotherSide() {
        val ahead = view(0.0).sight(leaf(0.0), 0.5f)
        // Turned to the left, the leaf moves to the right in the picture.
        val turned = view(12.0).sight(leaf(12.0), 0.5f)
        assertEquals(0f, ahead.angleTo(turned), 0.5f)
        val zoomed = view(12.0, zoom = 2f).sight(leaf(12.0, zoom = 2f), 0.5f)
        assertEquals(0f, ahead.angleTo(zoomed), 0.5f)
    }

    @Test
    fun aStepAroundTheLeafIs() {
        val ahead = view(0.0).sight(leaf(0.0), 0.5f)
        // The leaf stays in the middle while the person walks around it.
        assertEquals(20f, ahead.angleTo(view(20.0).sight(leaf(0.0), 0.5f)), 0.5f)
        // Without turning the phone, a step to the side moves the leaf in the picture.
        assertEquals(15f, ahead.angleTo(view(0.0).sight(leaf(15.0), 0.5f)), 0.5f)
        assertTrue(ahead.valid && ahead.leafRelative)
    }

    @Test
    fun aLeafSeenFromAboveHasAHigherSight() {
        // In the lower half of a level picture the leaf is below the phone.
        val below = view(0.0).sight(leaf(0.0, up = -0.3f), 0.5f)
        assertEquals(20.9f, below.elevationDegrees, 0.5f)
        assertEquals(0f, view(0.0).sight(leaf(0.0), 0.5f).elevationDegrees, 0.5f)
    }

    @Test
    fun aWidePictureIsCutAboveAndBelowInstead() {
        // 3:4 is the camera's own shape. A square view shows all of the width and less of the height.
        val native = view(0.0).sight(Box(0.9f, 0.45f, 1f, 0.55f), 0.75f)
        val square = view(0.0).sight(Box(0.9f, 0.45f, 1f, 0.55f), 1f)
        assertEquals(0f, native.angleTo(square), 0.2f)
    }

    @Test
    fun onlyAReadingCloseToTheImageCounts() {
        val aim = PhoneAim()
        assertNull(aim.at(100L))
        aim.add(1f, 0f, 0f, 0f, 100L)
        assertNotNull(aim.at(60L))
        assertNotNull(aim.at(200L))
        assertNull(aim.at(201L))
        // Two seconds are kept, however fast the sensor is.
        for (time in 101L..5_000L) aim.add(1f, 0f, 0f, 0f, time)
        assertNull(aim.at(100L))
        assertNotNull(aim.at(3_500L))
        assertNotNull(aim.at(5_050L))
    }
}
