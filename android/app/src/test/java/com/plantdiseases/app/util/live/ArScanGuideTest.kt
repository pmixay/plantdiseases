package com.plantdiseases.app.util.live

import android.app.Application
import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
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
        assertEquals(ArDirection.FIND, guide.observe(null, point, true).direction)
        assertEquals(ArDirection.FIND, guide.observe(null, null, true).direction)
        assertEquals(ArDirection.FIND, guide.observe(anchor, point, false).direction)
        assertEquals(ArDirection.TRACKING, guide.observe(null, null, true).direction)
        assertEquals(ArDirection.TRACKING, guide.observe(null, point, true).direction)
        assertEquals(ArDirection.RANGE, guide.observe(anchor, anchor.point, true).direction)
        assertTrue(guide.observe(anchor, null, true).covered.isEmpty())
        assertNull(guide.pose(anchor, anchor.point))
        val pose = checkNotNull(guide.pose(anchor, point))
        assertEquals(10f, pose.azimuthDegrees, 0.001f)
        assertEquals(5.7f, pose.elevationDegrees, 0.1f)
        val sector = pose.cameraSector
        assertEquals(ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS, sector)
        assertEquals(sector, guide.observe(anchor, point, true).current)
        repeat(30) {
            assertEquals(1, guide.observe(anchor, point, true).covered.size)
        }
    }

    @Test
    fun theRingFillsSectorBySectorAndHasNoTargetAfterAFullWalk() {
        repeat(24) {
            val point = camera((it % 12) * 30 + 15, it < 12)
            val progress = guide.observe(anchor, point, true)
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
        assertEquals(ArDirection.RIGHT, guide.observe(anchor, camera(1), true).direction)
        assertEquals(ArDirection.LEFT, ArScanGuide().observe(anchor, camera(359), true).direction)
    }
}
