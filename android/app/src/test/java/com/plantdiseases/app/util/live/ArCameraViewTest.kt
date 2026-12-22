package com.plantdiseases.app.util.live

import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.tan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Camera views built the way ARCore describes them, for the AR tests. */
internal object ArViews {
    const val FOCAL_X = 1.5f
    const val FOCAL_Y = 0.75f

    /** A camera at a place, turned to its own left by [yaw] degrees. Column major. */
    fun pose(x: Float, y: Float, z: Float, yaw: Float = 0f): FloatArray {
        val angle = Math.toRadians(yaw.toDouble())
        val c = cos(angle).toFloat()
        val s = sin(angle).toFloat()
        return floatArrayOf(c, 0f, -s, 0f, 0f, 1f, 0f, 0f, s, 0f, c, 0f, x, y, z, 1f)
    }

    fun projection(skewX: Float = 0f, skewY: Float = 0f) = FloatArray(16).also {
        it[0] = 2 * FOCAL_X
        it[5] = 2 * FOCAL_Y
        it[8] = skewX
        it[9] = skewY
        it[11] = -1f
    }

    fun at(timestampMs: Long, x: Float = 0f, y: Float = 0f, z: Float = 0f, yaw: Float = 0f): ArCameraView =
        checkNotNull(ArCameraView.of(timestampMs, pose(x, y, z, yaw), projection()))

    /** A box around the place where [point] is in [view]. */
    fun box(view: ArCameraView, point: ArWorldPoint, half: Float = 0.08f): Box {
        val depth = view.depth(point)
        val u = view.across(point, depth)
        val v = view.down(point, depth)
        return Box(u - half, v - half, u + half, v + half)
    }
}

class ArCameraViewTest {
    private val middle = Box(0.4f, 0.45f, 0.6f, 0.55f)

    @Test
    fun placesAgreeWithTheMatricesThatDrawOnTheCameraPicture() {
        val projection = ArViews.projection(0.1f, -0.06f)
        for (yaw in listOf(0f, 25f, -40f)) {
            val pose = ArViews.pose(0.3f, 1.2f, -0.4f, yaw)
            val view = checkNotNull(ArCameraView.of(1L, pose, projection))
            val point = ArWorldPoint(0.25f, 1.05f, -1.3f)
            val eye = FloatArray(3) { axis ->
                pose[axis * 4] * (point.x - 0.3f) + pose[axis * 4 + 1] * (point.y - 1.2f) + pose[axis * 4 + 2] * (point.z + 0.4f)
            }
            val right = (projection[0] * eye[0] + projection[8] * eye[2]) / -eye[2]
            val up = (projection[5] * eye[1] + projection[9] * eye[2]) / -eye[2]
            val depth = view.depth(point)
            assertEquals(-eye[2], depth, 1e-5f)
            assertEquals((right + 1) / 2, view.across(point, depth), 1e-5f)
            assertEquals((1 - up) / 2, view.down(point, depth), 1e-5f)
            val back = view.point(view.across(point, depth), view.down(point, depth), depth)
            assertTrue(back.distanceTo(point) < 1e-4f)
        }
    }

    @Test
    fun rightIsRightAndUpIsUp() {
        val view = ArViews.at(1L)
        assertTrue(view.across(ArWorldPoint(0.1f, 0f, -1f), 1f) > 0.5f)
        assertTrue(view.down(ArWorldPoint(0f, 0.1f, -1f), 1f) < 0.5f)
        assertTrue(view.depth(ArWorldPoint(0f, 0f, 1f)) < 0f)
    }

    @Test
    fun aBoxMovesAgainstTheCameraAndGrowsWhenItComesCloser() {
        val before = ArViews.at(1L)
        val leaf = ArWorldPoint(0f, 0f, -0.5f)
        val side = checkNotNull(ArViews.at(2L, x = 0.05f).follow(middle, before, leaf))
        assertEquals(0.5f - ArViews.FOCAL_X * 0.1f, side.centerX, 1e-4f)
        assertEquals(middle.width, side.width, 1e-4f)
        val close = checkNotNull(ArViews.at(2L, z = -0.25f).follow(middle, before, leaf))
        assertEquals(2 * middle.width, close.width, 1e-4f)
        assertEquals(0.5f, close.centerX, 1e-4f)
    }

    @Test
    fun turningThePhoneMovesABoxByTheSameAmountAtAnyDistance() {
        val before = ArViews.at(1L)
        val after = ArViews.at(2L, yaw = 5f)
        val expected = 0.5f + ArViews.FOCAL_X * tan(Math.toRadians(5.0)).toFloat()
        for (meters in listOf(0.3f, 2f)) {
            val moved = checkNotNull(after.follow(middle, before, before.point(0.5f, 0.5f, meters)))
            assertEquals(expected, moved.centerX, 1e-4f)
        }
    }

    @Test
    fun aLeafBehindTheCameraOrBesideTheViewHasNoBox() {
        val before = ArViews.at(1L)
        val leaf = ArWorldPoint(0f, 0f, -0.5f)
        assertNull(ArViews.at(2L, z = -0.6f).follow(middle, before, leaf))
        assertNull(ArViews.at(2L, yaw = 60f).follow(middle, before, leaf))
        assertNull(ArViews.at(2L, x = 0.3f).follow(middle, before, leaf))
        assertNotNull(ArViews.at(2L, x = 0.15f).follow(middle, before, leaf))
    }

    @Test
    fun brokenMatricesGiveNoView() {
        val pose = ArViews.pose(0f, 0f, 0f)
        assertNull(ArCameraView.of(1L, pose, FloatArray(16)))
        assertNull(ArCameraView.of(1L, pose.copyOf().also { it[12] = Float.NaN }, ArViews.projection()))
    }

    @Test
    fun historyFindsTheViewOfAnImageAndForgetsOldOnes() {
        val history = ArViewHistory()
        assertNull(history.at(0L))
        val views = List(200) { ArViews.at(it * 33L) }
        views.forEach(history::add)
        assertSame(views[199], history.latest)
        assertSame(views[150], history.at(150 * 33L))
        assertSame(views[150], history.at(150 * 33L + 10))
        assertNull(history.at(0L))
        history.lost()
        assertNull(history.latest)
        assertSame(views[199], history.at(199 * 33L))
    }
}
