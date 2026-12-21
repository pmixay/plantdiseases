package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArCoverageTest {
    private val anchor = ArPlantAnchor(ArWorldPoint(0f, 0f, 0f))

    @Test
    fun sectorsUseFrontZeroAndWrapAtFullTurn() {
        val grid = ArCoverageGrid(azimuthSectors = 12, heightBands = 2)
        val front = grid.sectorFor(anchor, ArWorldPoint(0f, 0f, -1f))
        val right = grid.sectorFor(anchor, ArWorldPoint(1f, 0f, 0f))
        assertEquals(0, front?.azimuthIndex)
        assertEquals(3, right?.azimuthIndex)
        assertEquals(front?.heightBand, right?.heightBand)
    }

    @Test
    fun observationsTrackCoverageAndRejectInvalidRange() {
        val grid = ArCoverageGrid(azimuthSectors = 4, heightBands = 2)
        assertNotNull(grid.observe(anchor, ArWorldPoint(0f, 0f, -1f)))
        assertEquals(0.125f, grid.coverageFraction, 0.0001f)
        assertNull(grid.observe(anchor, ArWorldPoint(0f, 0f, -0.01f)))
        assertNull(grid.observe(anchor, ArWorldPoint(0f, 2f, -1f)))
        assertNull(grid.observe(anchor, ArWorldPoint(0f, -2f, -1f)))
        assertNull(grid.observe(anchor, ArWorldPoint(Float.NaN, 0f, 0f)))
        assertFalse(grid.coveredSectors.isEmpty())
        assertEquals(8, grid.totalSectors)
    }

    @Test
    fun nextUncoveredPrefersCurrentHeadingAndHeight() {
        val grid = ArCoverageGrid(azimuthSectors = 4, heightBands = 2)
        grid.observe(anchor, ArWorldPoint(0f, 0f, -1f))
        val next = grid.nextUncovered(currentAzimuthDegrees = 135f, currentHeightBand = 0)
        assertNotNull(next)
        assertEquals(1, next?.azimuthIndex)
        assertEquals(0, next?.heightBand)
    }

    @Test
    fun relativePoseReportsStableAngleDistanceAndElevation() {
        val pose = ArCoverageGrid.relativePose(anchor, ArWorldPoint(1f, 1f, -1f))
        assertNotNull(pose)
        assertEquals(45f, pose!!.azimuthDegrees, 0.0001f)
        assertEquals(35.264f, pose.elevationDegrees, 0.01f)
        assertEquals(1.732f, pose.distanceMeters, 0.001f)
        assertTrue(pose.finite)
        assertNull(ArCoverageGrid.relativePose(anchor, ArWorldPoint(0f, 0f, 0f)))
    }
}
