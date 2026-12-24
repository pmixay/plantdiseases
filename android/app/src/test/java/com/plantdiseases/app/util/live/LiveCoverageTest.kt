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

/** The pass is sent by itself exactly when this names a reason. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveCoverageTest {
    private val coverage = LiveCoverage()
    private val leaf = VisibleLeaf(1, Box(0.1f, 0.1f, 0.6f, 0.6f), LeafState.SEEN, settled = true)
    private val covered = LiveFrame(listOf(leaf), Hint.KEEP_GOING, target = 1, finishedLeaves = 1, photos = 1)
    private val waiting = LiveFrame(
        listOf(leaf, leaf.copy(id = 2, settled = false)),
        Hint.KEEP_GOING,
        target = 4,
        finishedLeaves = 1,
        photos = 3,
    )

    /** One update every 200 ms, up to and including [to]. The first reason and its time. */
    private fun run(
        frame: LiveFrame,
        to: Long,
        from: Long = 0,
        blocked: Boolean = false,
        progress: (Long) -> Int = { 1 },
    ): Pair<EndReason, Long>? {
        for (time in from..to step 200) {
            coverage.update(time, frame, progress(time), blocked)?.let { return it to time }
        }
        return null
    }

    @Test
    fun theWorkerStopsAtTheLastFrameEvenBeforeTheUiReceivesIt() {
        val gate = LiveFrameGate()
        assertTrue(gate.ready(0L))
        gate.recorded(100L, null, waiting)
        assertFalse(gate.ready(165L))
        assertTrue(gate.ready(166L))
        gate.recorded(200L, 1f, null)
        assertFalse(gate.ready(399L))
        assertTrue(gate.ready(400L))
        gate.recorded(400L, null, waiting.copy(endReason = EndReason.IDLE))
        assertFalse(gate.ready(50_000L))
        val stopped = LiveFrameGate()
        stopped.stop()
        assertFalse(stopped.ready(50_000L))
    }

    @Test
    fun theGoalNeedsEveryLeafSettledAndNoOpenFlag() {
        assertTrue(covered.covered)
        assertFalse(covered.copy(target = 2).covered)
        assertFalse(covered.copy(flagged = 1).covered)
        assertFalse(covered.copy(leaves = emptyList()).covered)
        val busy = leaf.copy(id = 2, settled = false)
        assertFalse(covered.copy(leaves = listOf(leaf, busy)).covered)
        assertTrue(covered.copy(leaves = listOf(leaf, busy.copy(skipped = true))).covered)
        // A full sample does not wait for the other leaves of a dense plant.
        assertTrue(covered.copy(leaves = listOf(leaf, busy), scanType = ScanType.SAMPLE).covered)
    }

    @Test
    fun aReachedGoalEndsThePassOnceNothingNewCameForAMoment() {
        assertEquals(EndReason.COVERED to 1_600L, run(covered, 30_000))
        // Another leaf every 1.2 s, the last one at 6 s.
        assertEquals(EndReason.COVERED to 7_600L, LiveCoverageTest().run(covered, 30_000) { (minOf(it, 6_000L) / 1_200L).toInt() + 1 })
        // The spacing of a sample and the walk around the plant are time enough.
        val sample = covered.copy(scanType = ScanType.SAMPLE)
        assertEquals(EndReason.COVERED, LiveCoverage().update(0L, sample, 1, false))
        assertEquals(EndReason.COVERED, LiveCoverage().update(0L, covered.copy(angles = 3), 1, false))
    }

    @Test
    fun anArWalkNeedsThreeDirectionsAndNoFullRing() {
        assertFalse(covered.copy(angles = 2).covered)
        assertTrue(covered.copy(angles = 3).covered)
        assertNull(coverage.update(0L, covered.copy(angles = 2), 1, false))
        assertEquals(EndReason.COVERED, coverage.update(200L, covered.copy(angles = 3), 2, false))
    }

    @Test
    fun nothingNewEndsThePassOnlyWithEnoughPhotosAndTime() {
        assertEquals(EndReason.IDLE to 6_000L, run(waiting, 30_000))
        // The last new thing came at 5 s.
        assertEquals(EndReason.IDLE to 9_000L, LiveCoverageTest().run(waiting, 30_000) { if (it < 5_000) 1 else 2 })
        // Two photos are enough only when the plant shows no more than two leaves.
        assertEquals(EndReason.TIME, LiveCoverageTest().run(waiting.copy(photos = 2), 30_000)?.first)
        assertEquals(EndReason.IDLE, LiveCoverageTest().run(waiting.copy(photos = 2, target = 2), 30_000)?.first)
    }

    @Test
    fun lookingAwayDoesNotLowerTheNumberOfPhotosThePassWaitsFor() {
        val one = waiting.copy(photos = 1, target = 3)
        val away = one.copy(leaves = emptyList(), target = 0, finishedLeaves = 0)
        assertNull(run(one, 1_000))
        assertEquals(EndReason.TIME, run(away, 60_000, from = 1_200)?.first)
        // A goal that falls while leaves are in view is a real one: the pass gave up on the others.
        val other = LiveCoverageTest()
        assertNull(other.run(one, 1_000))
        assertNull(other.run(one.copy(target = 1), 1_200, from = 1_200))
        assertEquals(EndReason.IDLE to 6_000L, other.run(away, 60_000, from = 1_400))
    }

    @Test
    fun theLongestTimeCountsFromTheFirstPhotoAndNothingEndsWithoutOne() {
        val empty = waiting.copy(photos = 0)
        assertNull(run(empty, 60_000))
        assertNull(coverage.update(60_200L, covered.copy(photos = 0), 1, false))
        assertEquals(
            EndReason.TIME to 85_400L,
            run(waiting, 100_000, from = 60_400) { (it / 1_000).toInt() },
        )
    }

    @Test
    fun aTappedLeafWithoutItsPhotoHoldsEveryEndButTheLongestTime() {
        assertNull(coverage.update(0L, covered, 1, true))
        assertEquals(EndReason.TIME to 25_000L, run(covered, 60_000, from = 200, blocked = true))
    }

    @Test
    fun aPauseIsNotScanning() {
        assertNull(run(waiting, 3_000))
        assertNull(coverage.update(63_000L, waiting, 1, false))
        assertEquals(EndReason.IDLE to 65_000L, run(waiting, 90_000, from = 63_200))
    }
}
