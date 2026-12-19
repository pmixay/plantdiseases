package com.plantdiseases.app.util.live

import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArScanGuideTest {
    private val guide = ArScanGuide()
    private val anchor = ArPlantAnchor(ArWorldPoint(0f, 0f, 0f))
    private fun camera(degrees: Int, high: Boolean = true): ArWorldPoint {
        val angle = Math.toRadians(degrees.toDouble())
        return ArWorldPoint(sin(angle).toFloat(), if (high) 0.1f else -0.1f, -cos(angle).toFloat())
    }

    @Test
    fun onlyTrackedFramesWithLeavesCount() {
        val point = camera(10)
        assertNull(guide.pose(null, point))
        assertEquals(ArDirection.AIM, guide.observe(null, point, false, true).direction)
        assertEquals(ArDirection.RETRY, guide.observe(null, point, true, true).direction)
        assertEquals(ArDirection.FIND, guide.observe(anchor, point, false, false).direction)
        assertEquals(ArDirection.TRACKING, guide.observe(null, null, false, true).direction)
        assertEquals(ArDirection.RANGE, guide.observe(anchor, anchor.point, false, true).direction)
        assertTrue(guide.observe(anchor, null, false, true).covered.isEmpty())
        assertNull(guide.pose(anchor, anchor.point))
        assertEquals(10f, guide.pose(anchor, point)!!.azimuthDegrees, 0.001f)
        repeat(30) {
            assertEquals(1, guide.observe(anchor, point, false, true).covered.size)
        }
    }

    @Test
    fun coverageRequiresSeventeenDistinctSectorsAndNoNewTargetAfterFullPass() {
        repeat(24) {
            val point = camera((it % 12) * 30 + 15, it < 12)
            val progress = guide.observe(anchor, point, false, true)
            assertFalse(progress.needsAnchor)
            assertEquals(it >= 16, progress.sufficient)
            assertEquals(it + 1, progress.covered.size)
            if (it == 23) {
                assertEquals(ArDirection.COVERED, progress.direction)
                assertNull(progress.target)
            } else {
                assertTrue(progress.target !in progress.covered)
            }
        }
    }

    @Test
    fun nearestDirectionWrapsAcrossNorth() {
        assertEquals(ArDirection.RIGHT, guide.observe(anchor, camera(1), false, true).direction)
        assertEquals(ArDirection.LEFT, ArScanGuide().observe(anchor, camera(359), false, true).direction)
    }
}
