package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The pass is sent by itself exactly when this says the plant is fully covered. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveCoverageTest {
    private val leaf = VisibleLeaf(1, Box(0.1f, 0.1f, 0.6f, 0.6f), LeafState.HEALTHY)
    private val ready = LiveFrame(listOf(leaf), Hint.KEEP_GOING, ready = true)
    private val unfinished = LiveFrame(listOf(leaf, leaf.copy(id = 2)), Hint.KEEP_GOING, ready = false, pending = 2)

    private fun progress(covered: Int) =
        ArProgress(ArDirection.LEFT, (0 until covered).toSet(), 24, null, null)

    @Test
    fun twoDimensionalPassIsCoveredWhenEveryLeafInViewIsFinished() {
        assertTrue(LiveCoverage.complete(ready, null, ar = false))
        assertNull(LiveCoverage.gap(ready, null, ar = false))
        assertEquals(CoverageGap.Leaves(2), LiveCoverage.gap(unfinished, null, ar = false))
        assertFalse(LiveCoverage.complete(unfinished, null, ar = false))
        // A frame without its count still reports at least one leaf to finish.
        assertEquals(CoverageGap.Leaves(1), LiveCoverage.gap(unfinished.copy(pending = 0), null, ar = false))
    }

    @Test
    fun nothingInViewIsNeverCovered() {
        assertEquals(CoverageGap.NoLeaves, LiveCoverage.gap(null, null, ar = false))
        val empty = LiveFrame(emptyList(), Hint.FIND_LEAVES, ready = false)
        assertEquals(CoverageGap.NoLeaves, LiveCoverage.gap(empty, null, ar = false))
        assertFalse(LiveCoverage.complete(null, progress(24), ar = true))
    }

    @Test
    fun arPassAlsoNeedsSeventeenOfTwentyFourSectors() {
        assertEquals(17, LiveCoverage.sectorsNeeded(24))
        assertEquals(CoverageGap.Sectors(16, 17), LiveCoverage.gap(ready, progress(16), ar = true))
        assertFalse(LiveCoverage.complete(ready, progress(16), ar = true))
        assertTrue(LiveCoverage.complete(ready, progress(17), ar = true))
        // Sectors alone are not enough while a leaf still needs a view.
        assertEquals(CoverageGap.Leaves(2), LiveCoverage.gap(unfinished, progress(24), ar = true))
        // Before the plant centre is set there is no progress at all.
        assertEquals(CoverageGap.Sectors(0, 17), LiveCoverage.gap(ready, null, ar = true))
    }

    @Test
    fun passFramesDriveTheTriggerEndToEnd() {
        val pass = LivePass()
        val healthy = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "healthy") 1f else 0f }
        val detection = listOf(LeafDetection(Box(0f, 0f, 0.5f, 1f), 1f))
        val first = pass.observe(detection, 100L, { LeafObservation(Quality(320, 200.0, 0.5f), healthy, false, 0L) }) {
            byteArrayOf(1)
        }
        assertFalse(LiveCoverage.complete(first, null, ar = false))
        val second = pass.observe(detection, 200L, { LeafObservation(Quality(240, 200.0, 0.5f), healthy, false, -1L) }) {
            byteArrayOf(2)
        }
        assertTrue(LiveCoverage.complete(second, null, ar = false))
        assertEquals(0, second.pending)
    }
}
