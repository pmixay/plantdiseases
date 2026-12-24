package com.plantdiseases.app.util.live

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LeafTilesTest {
    private val grid = LeafTiles(900, 450)
    private val square = Box(0f, 0f, 1f, 1f)

    @Test
    fun fastFramesRunOnlyTheWholeFrameAndLeaveTheCpuCursorAlone() {
        val cadence = TileCadence()
        val visits = mutableListOf<LeafTile>()
        repeat(6) { index ->
            grid.merge(true, 0.5f, cadence.next(index * 100L, false)) {
                visits.add(it)
                emptyList()
            }
        }
        assertEquals(6, visits.count { it == grid.frame })
        assertEquals(grid.corners + grid.corners, visits.filter { it != grid.frame })
        val cpu = TileCadence()
        visits.clear()
        repeat(8) { index ->
            grid.merge(false, 0.5f, cpu.next(index * 150L, true)) {
                visits.add(it)
                emptyList()
            }
        }
        assertEquals(grid.corners, visits.filter { it != grid.frame })
        val slow = TileCadence()
        assertTrue(slow.next(0L, false))
        assertFalse(slow.next(400L, false))
        assertFalse(slow.next(650L, false))
        assertTrue(slow.next(800L, false))
    }

    @Test
    fun twentyPercentOverlapAndCornerProjectionSurviveOddSizes() {
        assertEquals(LeafTile(400, 200, 500, 250), grid.corners.last())
        val odd = LeafTiles(901, 451)
        val mapped = odd.corners.last().project(square, odd.frame)
        assertEquals(1f, mapped.right, 0f)
        assertEquals(1f, mapped.bottom, 0f)
        assertTrue(mapped.left < 0.5f && mapped.top < 0.5f)
        val corner = grid.corners.first()
        assertEquals(0, corner.cuts(Box(0f, 0f, 0.3f, 0.3f), grid.frame))
        val right = corner.cuts(Box(0.6f, 0.2f, 1f, 0.4f), grid.frame)
        val bottom = corner.cuts(Box(0.2f, 0.6f, 0.4f, 1f), grid.frame)
        assertTrue(right != 0 && bottom != 0 && right != bottom)
        assertEquals(right or bottom, corner.cuts(Box(0.6f, 0.6f, 1f, 1f), grid.frame))
    }

    @Test
    fun cpuCyclesCornersAndAcceleratedFramesRunAllFive() {
        repeat(8) { assertEquals(listOf(it % 4), grid.next(false).toList()) }
        val visited = mutableListOf<LeafTile>()
        grid.merge(true, 0.5f) {
            visited.add(it)
            emptyList()
        }
        assertEquals(listOf(grid.frame) + grid.corners, visited)
    }

    @Test
    fun fragmentCannotDisplaceCompleteBoxOrConfirmItself() {
        val partial = LeafDetection(Box(0.7f, 0.2f, 1f, 0.4f), 0.95f)
        val full = LeafDetection(Box(350 / 900f, 50 / 450f, 510 / 900f, 100 / 450f), 0.7f)
        fun merge(frame: List<LeafDetection>) = grid.merge(true, 0.5f) {
            when (it) {
                grid.frame -> frame
                grid.corners.first() -> listOf(partial, partial)
                else -> emptyList()
            }
        }
        assertTrue(merge(emptyList()).isEmpty())
        assertEquals(listOf(full), merge(listOf(full)))
    }

    @Test
    fun differentTilesCanConfirmAndMergeAtSidecarIou() {
        val left = LeafDetection(Box(0.8f, 0.2f, 1f, 0.4f), 0.9f)
        val right = LeafDetection(Box(0f, 0.2f, 0.2f, 0.4f), 0.8f)
        val merged = grid.merge(true, 0.5f) {
            when (it) {
                grid.corners[0] -> listOf(left)
                grid.corners[1] -> listOf(right)
                else -> emptyList()
            }
        }
        assertEquals(0.9f, merged.single().score, 0f)
        assertEquals(400 / 900f, merged.single().box.left, 0.0001f)
    }

    @Test
    fun slicesOfOneLeafCutByTheSameEdgeAreNotASecondLeaf() {
        val tiles = LeafTiles(1080, 1440)
        val leaf = LeafDetection(Box(0.45f, 0.42f, 0.64f, 0.58f), 0.8f)

        // Tiles 0 and 2 both end inside the leaf, at x = 600. Each reports the part it sees.
        fun slice(tile: LeafTile, top: Float, bottom: Float) = LeafDetection(
            Box(
                leaf.box.left * 1080 / tile.width,
                (top * 1440 - tile.y) / tile.height,
                1f,
                (bottom * 1440 - tile.y) / tile.height,
            ),
            0.9f,
        )
        fun merge(whole: Boolean) = tiles.merge(true, 0.5f) {
            when (it) {
                tiles.frame -> if (whole) listOf(leaf) else emptyList()
                tiles.corners[0] -> listOf(slice(it, 0.42f, 0.55f))
                tiles.corners[2] -> listOf(slice(it, 0.45f, 0.58f))
                else -> emptyList()
            }
        }
        assertEquals(listOf(leaf), merge(true))
        assertTrue(merge(false).isEmpty())
    }

    @Test
    fun aSliceInsideACompleteBoxIsDroppedEvenWhenTwoDifferentEdgesConfirmIt() {
        val whole = LeafDetection(Box(0.1f, 0.1f, 0.9f, 0.9f), 0.7f)
        fun merge(frame: List<LeafDetection>) = grid.merge(true, 0.5f) {
            when (it) {
                grid.frame -> frame
                grid.corners[0] -> listOf(LeafDetection(Box(0.8f, 0.4f, 1f, 0.8f), 0.9f))
                grid.corners[1] -> listOf(LeafDetection(Box(0f, 0.4f, 0.2f, 0.8f), 0.8f))
                else -> emptyList()
            }
        }
        assertEquals(1, merge(emptyList()).size)
        assertEquals(listOf(whole), merge(listOf(whole)))
    }

    @Test
    fun mergedCapBoundsDrawingAndDenseTracksKeepIdsWhenRankReverses() {
        val many = (0 until 80).map {
            val x = it % 10 / 10f
            val y = it / 10 / 10f
            LeafDetection(Box(x, y, x + 0.05f, y + 0.05f), 0.8f)
        }
        val merged = grid.merge(false, 0.5f) { if (it == grid.frame) many else emptyList() }
        assertEquals(LeafTiles.MAX_MERGED, merged.size)
        val tracker = LeafTracker()
        val before = tracker.update(merged, 0).associate { it.box to it.id }
        val after = tracker.update(merged.reversed(), 100).associate { it.box to it.id }
        assertEquals(before, after)
    }

    @Test
    fun cameraRanksCpuFirstThenTextureWithinPixelBudget() {
        val small = ArStreamSize(640, 480, 8_000_000L)
        val hd = ArStreamSize(1920, 1080, 2_000_000L)
        val huge = ArStreamSize(3840, 2160, 8_000_000L)
        assertEquals(2, ArStreamSize.best(listOf(small, hd, hd.copy(texturePixels = 3_000_000L), huge)))
        assertNull(ArStreamSize.best(listOf(huge)))
        assertNull(ArStreamSize.best(emptyList()))
    }

    @Test
    fun largestLeafGetsPeriodicMeteringButTapsTakePriority() {
        val meter = LeafMetering()
        val leaf = VisibleLeaf(1, square, LeafState.SCANNING)
        val small = leaf.copy(id = 2, box = square.copy(right = 0.5f))
        val pair = listOf(small, leaf)
        assertNull(meter.target(emptyList(), 0))
        assertEquals(square, meter.target(pair, 0))
        assertNull(meter.target(listOf(small), 3999))
        assertNull(meter.target(pair, 4000))
        assertEquals(square, meter.target(pair, 8000))
        meter.tapped(9000)
        assertNull(meter.target(pair, 13999))
        assertEquals(small.box, meter.target(listOf(small), 14000))
        assertEquals(small.box, LeafMetering().target(listOf(leaf, small.copy(locked = true)), 0))
    }
}
