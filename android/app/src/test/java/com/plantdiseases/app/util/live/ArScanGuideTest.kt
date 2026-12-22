package com.plantdiseases.app.util.live

import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArScanGuideTest {
    private val guide = ArScanGuide()
    private val centre = ArWorldPoint(0f, 0f, 0f)

    private fun camera(degrees: Int, height: Float = 0.1f): ArWorldPoint {
        val angle = Math.toRadians(degrees.toDouble())
        return ArWorldPoint(sin(angle).toFloat(), height, -cos(angle).toFloat())
    }

    @Test
    fun oneInstructionForEveryState() {
        val point = camera(10)
        assertEquals(ArDirection.TRACKING, guide.observe(null, null, false).direction)
        assertEquals(ArDirection.FIND, guide.observe(null, point, false).direction)
        assertEquals(ArDirection.AIM, guide.observe(null, point, true).direction)
        assertEquals(ArDirection.TRACKING, guide.observe(centre, null, true).direction)
        assertEquals(ArDirection.RANGE, guide.observe(centre, centre, true).direction)
        val unseen = guide.observe(centre, point, false)
        assertEquals(ArDirection.FIND, unseen.direction)
        assertTrue(unseen.covered.isEmpty())
        assertEquals(0, unseen.current)
        assertEquals(setOf(0), guide.observe(centre, point, true).covered)
    }

    @Test
    fun thePoseCarriesTheDirection() {
        val point = camera(100)
        assertNull(guide.pose(null, point))
        assertNull(guide.pose(centre, null))
        assertNull(guide.pose(centre, centre))
        val pose = checkNotNull(guide.pose(centre, point))
        assertEquals(100f, pose.azimuthDegrees, 0.001f)
        assertEquals(3, pose.cameraSector)
        assertEquals(3, guide.observe(centre, point, true).current)
    }

    @Test
    fun threeDirectionsAreEnoughAndTheRestIsStillOffered() {
        for (step in 0 until 12) {
            val height = if (step % 2 == 0) 0.4f else -0.4f
            var progress = guide.observe(centre, camera(step * 30 + 15, height), true)
            repeat(5) {
                progress = guide.observe(centre, camera(step * 30 + 15, height), true)
            }
            assertEquals(step + 1, progress.covered.size)
            assertEquals(12, progress.total)
            assertEquals(step >= 2, progress.sufficient)
            if (step == 11) {
                assertEquals(ArDirection.COVERED, progress.direction)
                assertNull(progress.target)
            } else {
                assertTrue(checkNotNull(progress.target) !in progress.covered)
            }
        }
    }

    @Test
    fun theArrowPointsToTheNearestMissingDirectionAcrossNorth() {
        assertEquals(ArDirection.RIGHT, guide.observe(centre, camera(1), true).direction)
        assertEquals(ArDirection.LEFT, ArScanGuide().observe(centre, camera(359), true).direction)
    }

    @Test
    fun aNewCentreStartsTheDirectionsAgain() {
        guide.observe(centre, camera(10), true)
        guide.reset()
        assertTrue(guide.observe(centre, camera(10), false).covered.isEmpty())
    }
}
