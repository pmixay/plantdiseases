package com.plantdiseases.app.util.live

import java.nio.ByteBuffer
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraMotionTest {
    private val random = Random(5)
    private val estimator = MotionEstimator()

    /** Leaves and soil: something to hold on to in every direction. */
    private fun plants(x: Float, y: Float) = 120f +
        30f * sin(0.31f * x + 0.8f) * cos(0.23f * y) +
        25f * sin(0.12f * x - 0.17f * y + 1f) +
        15f * cos(0.55f * x + 0.41f * y)

    /** The scene after it moved by [dx], [dy] cells and grew by [zoom] around the centre. */
    private fun see(
        dx: Float = 0f,
        dy: Float = 0f,
        zoom: Float = 1f,
        noise: Float = 0f,
        scene: (Float, Float) -> Float = ::plants,
    ): FrameShift? {
        val picture = estimator.next(COLUMNS, ROWS)
        val centreX = (COLUMNS - 1) / 2f
        val centreY = (ROWS - 1) / 2f
        for (row in 0 until ROWS) {
            for (column in 0 until COLUMNS) {
                val x = centreX + (column - centreX - dx) / zoom
                val y = centreY + (row - centreY - dy) / zoom
                picture[row * COLUMNS + column] = scene(x, y) + noise * (random.nextFloat() * 2f - 1f)
            }
        }
        return estimator.track()
    }

    private fun assertMove(dx: Float, dy: Float, zoom: Float, actual: FrameShift?) {
        val move = checkNotNull(actual)
        assertEquals(dx, move.dx, 0.01f)
        assertEquals(dy, move.dy, 0.01f)
        assertEquals(zoom, move.scale, 0.01f)
    }

    @Test
    fun aLongNoisyWalkIsFollowedWithinOnePercentOfTheView() {
        for (step in 0 until 16) {
            val zoom = 1.006f.pow(step)
            val place = see(1.7f * step, -1.1f * step, zoom, noise = 4f)
            assertMove(1.7f * step / COLUMNS, -1.1f * step / ROWS, zoom, place)
        }
        assertEquals(1, estimator.scene)
    }

    @Test
    fun aFastSwingOfASeventhOfTheViewIsStillFound() {
        see()
        assertMove(7f / COLUMNS, 5f / ROWS, 1f, see(7f, 5f))
    }

    @Test
    fun wallsStripesAndNoiseGiveNoMoveInsteadOfAWrongOne() {
        repeat(3) { assertNull(see(it.toFloat(), noise = 2f) { _, _ -> 128f }) }
        assertEquals(128f, estimator.mean, 1f)
        val stripes = { x: Float, _: Float -> 128f + 60f * sin(0.6f * x) }
        repeat(3) { assertNull(see(it.toFloat(), noise = 2f, scene = stripes)) }
    }

    @Test
    fun oneLostPictureIsBridgedAndAnotherSceneStartsOver() {
        assertNotNull(see())
        assertNull(see { _, _ -> 128f })
        assertMove(1f / COLUMNS, 0f, 1f, see(1f))
        val scene = estimator.scene
        val elsewhere = { x: Float, y: Float -> plants(3f * y + 90f, 2f * x - 40f) }
        repeat(5) { see(scene = elsewhere) }
        assertEquals(scene + 1, estimator.scene)
    }

    /** Two sensor pixels per cell, with padding behind each row. */
    private fun plane(dx: Int, dy: Int): YuvPlane {
        val stride = WIDTH + 8
        val bytes = ByteArray(stride * HEIGHT)
        for (y in 0 until HEIGHT) {
            for (x in 0 until WIDTH) bytes[y * stride + x] = plants((x - dx) / 2f, (y - dy) / 2f).toInt().toByte()
        }
        return YuvPlane(ByteBuffer.wrap(bytes), stride, 1)
    }

    @Test
    fun boxesFollowTheUprightPictureOfATurnedSensor() {
        val motion = CameraMotion()
        motion.track(plane(0, 0), 0, 0, WIDTH, HEIGHT, 90, 1_000L)
        motion.track(plane(8, -4), 0, 0, WIDTH, HEIGHT, 90, 1_033L)
        // To the right on the sensor is down in the upright picture, and up is to the right.
        assertMove(4f / HEIGHT, 8f / WIDTH, 1f, motion.between(1_000L, 1_033L))
        assertNull(motion.between(500L, 1_033L))
        assertEquals(0.47f, checkNotNull(motion.brightness), 0.06f)
        val leaf = VisibleLeaf(1, Box(0.4f, 0.4f, 0.6f, 0.6f), 1_000L)
        val moved = checkNotNull(motion.project(leaf))
        assertEquals(0.4f + 4f / HEIGHT, moved.left, 0.01f)
        assertEquals(0.6f + 8f / WIDTH, moved.bottom, 0.01f)
        assertEquals(leaf.box.top, checkNotNull(motion.project(leaf.copy(seenMs = 1_033L))).top, 0.0001f)
        assertNull(motion.project(leaf.copy(box = Box(1.2f, 0.4f, 1.4f, 0.6f), seenMs = 1_033L)))
        // Without a known move a box stays where it was seen.
        assertEquals(leaf.box, motion.project(leaf.copy(seenMs = 500L)))
    }

    @Test
    fun movesUndoAndTurnBackIntoThemselves() {
        val move = FrameShift(0.1f, -0.05f, 1.25f)
        val box = Box(0.2f, 0.3f, 0.5f, 0.7f)
        val back = move.inverse().apply(move.apply(box))
        assertEquals(box.left, back.left, 0.0001f)
        assertEquals(box.bottom, back.bottom, 0.0001f)
        assertEquals(move, move.turned(90).turned(270))
        assertEquals(move.turned(180), move.turned(90).turned(90))
    }

    @Test
    fun aPhotoBetweenTwoImagesGetsAPlaceBetweenThemButNeverAcrossACut() {
        val history = MotionHistory()
        assertNull(history.since(0L))
        history.add(1_000L, 1, FrameShift())
        history.add(1_100L, 1, FrameShift(dx = 0.1f))
        history.add(1_050L, 1, FrameShift(dx = 9f))
        assertEquals(0.05f, checkNotNull(history.between(1_000L, 1_050L)).dx, 0.0001f)
        assertEquals(0.05f, checkNotNull(history.since(1_050L)).dx, 0.0001f)
        assertNull(history.between(900L, 1_100L))
        assertNull(history.between(1_000L, 1_300L))
        history.add(1_200L, 2, FrameShift())
        assertNull(history.between(1_100L, 1_200L))
        assertNull(history.since(1_150L))
        assertEquals(1f, checkNotNull(history.since(1_200L)).scale, 0f)
    }

    @Test
    fun onlyAPhoneHeldStillForAMomentIsSteady() {
        val history = MotionHistory()
        repeat(5) { history.add(1_000L + it * 33L, 1, FrameShift(dx = it * 0.0005f)) }
        assertFalse(history.steady(1_140L))
        repeat(6) { history.add(1_165L + it * 33L, 1, FrameShift(dx = 0.003f)) }
        assertTrue(history.steady(1_340L))
        assertFalse(history.steady(1_600L))
        history.add(1_363L, 1, FrameShift(dx = 0.05f))
        assertFalse(history.steady(1_370L))
    }

    private companion object {
        const val COLUMNS = 48
        const val ROWS = 36
        const val WIDTH = 192
        const val HEIGHT = 144
    }
}
