package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class ArCoverageTest {
    private val centre = ArWorldPoint(0f, 0f, 0f)

    private fun sector(x: Float, y: Float, z: Float) =
        ArCoverageGrid.relativePose(centre, ArWorldPoint(x, y, z))?.let { ArCoverageGrid.sector(it) }

    @Test
    fun sectorsStartInFrontAndGoAroundOnce() {
        assertEquals(0, sector(0.01f, 0f, -1f))
        assertEquals(3, sector(1f, 0f, 0.01f))
        assertEquals(6, sector(-0.01f, 0f, 1f))
        assertEquals(11, sector(-0.01f, 0f, -1f))
    }

    @Test
    fun heightDoesNotMakeAnotherDirection() {
        assertEquals(sector(0.1f, 0f, -0.5f), sector(0.1f, 0.6f, -0.5f))
        assertEquals(sector(0.1f, 0f, -0.5f), sector(0.1f, -0.6f, -0.5f))
    }

    @Test
    fun aPlaceWithoutAClearDirectionHasNoSector() {
        assertNull(sector(0f, 0f, 0f))
        assertNull(sector(0f, 0f, -0.05f))
        assertNull(sector(0.15f, 1f, 0f))
        assertNull(sector(0f, 0f, -5f))
        assertNull(sector(Float.NaN, 0f, -1f))
    }

    @Test
    fun theNextDirectionIsTheNearestAndDoesNotFlip() {
        val grid = ArCoverageGrid()
        grid.observe(0)
        assertEquals(1, grid.nextUncovered(20f, null))
        assertEquals(11, grid.nextUncovered(10f, null))
        assertEquals(1, grid.nextUncovered(10f, 1))
        // Walking the other way settles it.
        grid.observe(11)
        assertEquals(10, grid.nextUncovered(345f, 1))
        for (sector in 0 until grid.totalSectors) grid.observe(sector)
        assertNull(grid.nextUncovered(10f, 1))
        grid.clear()
        assertEquals(0, grid.covered.size)
    }

    @Test
    fun relativePoseReportsStableAngleDistanceAndElevation() {
        val pose = ArCoverageGrid.relativePose(centre, ArWorldPoint(1f, 1f, -1f))
        assertNotNull(pose)
        assertEquals(45f, checkNotNull(pose).azimuthDegrees, 0.0001f)
        assertEquals(35.264f, pose.elevationDegrees, 0.01f)
        assertEquals(1.732f, pose.distanceMeters, 0.001f)
    }
}
