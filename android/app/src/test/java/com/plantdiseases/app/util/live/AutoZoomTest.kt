package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AutoZoomTest {
    private val zoom = AutoZoom()
    private val small = listOf(LeafSize(Box(0.4f, 0.4f, 0.5f, 0.5f), 159))
    private val fine = listOf(LeafSize(Box(0.3f, 0.3f, 0.6f, 0.6f), 160))
    private val huge = listOf(LeafSize(Box(0.05f, 0.3f, 0.95f, 0.6f), 400))

    private fun step(now: Long, leaves: List<LeafSize>, ratio: Float = 1f) = zoom.update(now, leaves, ratio, false)

    @Test
    fun leavesThatStayTooSmallTakeOneStepUpToTheLimit() {
        assertNull(step(0, small))
        assertNull(step(1_199, small))
        assertEquals(1.4f, step(1_200, small)!!, 0.001f)
        assertNull(step(1_300, small, 1.4f))
        assertNull(step(2_499, small, 1.4f))
        assertEquals(1.96f, step(2_500, small, 1.4f)!!, 0.001f)
        assertNull(step(2_600, small, 1.96f))
        assertEquals(2.5f, step(3_800, small, 1.96f)!!, 0.001f)
        assertNull(step(3_900, small, 2.5f))
        assertNull(step(9_000, small, 2.5f))
    }

    @Test
    fun oneLeafOfTheRightSizeOrNoLeafAtAllKeepsTheZoom() {
        assertNull(step(0, small))
        assertNull(step(600, small + fine))
        assertNull(step(1_300, small))
        assertNull(step(2_499, small))
        assertNull(step(2_500, emptyList()))
        assertNull(step(9_000, emptyList()))
    }

    @Test
    fun aStepThatLosesTheLeavesOrFillsTheFrameIsTakenBack() {
        step(0, small)
        assertEquals(1.4f, step(1_200, small)!!, 0.001f)
        assertNull(step(1_300, emptyList(), 1.4f))
        assertNull(step(2_799, emptyList(), 1.4f))
        assertEquals(1f, step(2_800, emptyList(), 1.4f)!!, 0.001f)
        // Now at the start again: lost leaves cannot zoom out any further.
        assertNull(step(2_900, emptyList()))
        assertNull(step(9_000, emptyList()))
        step(9_100, small)
        assertEquals(1.4f, step(10_300, small)!!, 0.001f)
        assertEquals(1f, step(10_400, huge, 1.4f)!!, 0.001f)
    }

    @Test
    fun aPassChangesTheZoomAtMostFourTimes() {
        var now = 0L
        repeat(2) {
            step(now, small)
            assertEquals(1.4f, step(now + 1_200, small)!!, 0.001f)
            assertEquals(1f, step(now + 1_300, huge, 1.4f)!!, 0.001f)
            now += 2_000
        }
        step(now, small)
        assertNull(step(now + 5_000, small))
    }

    @Test
    fun theWayBackOutStaysOpenAfterTheLastChange() {
        for (leaves in listOf(emptyList(), huge)) {
            val camera = AutoZoom()
            var ratio = 1f
            fun watch(seen: List<LeafSize>, from: Long, to: Long) {
                for (now in from..to step 100L) camera.update(now, seen, ratio, false)?.let { ratio = it }
            }
            watch(small, 0, 4_000)
            assertEquals(2.5f, ratio, 0.001f)
            watch(leaves, 4_100, 10_000)
            assertEquals(1f, ratio, 0.001f)
            // More than four changes are behind it, so there is no other step in.
            watch(small, 10_100, 20_000)
            assertEquals(1f, ratio, 0.001f)
        }
    }

    @Test
    fun aPinchLeavesTheZoomToTheUserForTheRestOfThePass() {
        step(0, small)
        assertNull(zoom.update(1_200, small, 1f, pinched = true))
        assertNull(step(1_300, small))
        assertNull(step(9_000, small))
    }

    @Test
    fun theCameraMayAllowLessThanTheLimit() {
        val weak = AutoZoom(maxRatio = 1.2f)
        assertNull(weak.update(0, small, 1f, false))
        assertEquals(1.2f, weak.update(1_200, small, 1f, false)!!, 0.001f)
        assertNull(weak.update(1_300, small, 1.2f, false))
        assertNull(weak.update(9_000, small, 1.2f, false))
    }

    @Test
    fun sizesAreInCameraPixelsAndLeaveOutLargeObjectsThatAreNoLeaves() {
        val far = VisibleLeaf(1, Box(0.1f, 0.1f, 0.2f, 0.15f), LeafState.SCANNING, skipped = true)
        val pot = VisibleLeaf(2, Box(0.4f, 0.4f, 0.8f, 0.9f), LeafState.SCANNING, skipped = true)
        val sizes = AutoZoom.sizes(listOf(far, pot), 1_080, 1_440)
        assertEquals(listOf(far.box), sizes.map { it.box })
        assertEquals(72f, sizes.single().shortSidePx.toFloat(), 1f)
        assertEquals(2, AutoZoom.sizes(listOf(far, pot.copy(skipped = false)), 1_080, 1_440).size)
    }
}
