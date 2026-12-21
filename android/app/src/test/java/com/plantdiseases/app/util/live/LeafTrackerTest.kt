package com.plantdiseases.app.util.live

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LeafTrackerTest {
    private val tracker = LeafTracker()

    private fun leaf(left: Float, score: Float = 0.9f) =
        LeafDetection(Box(left, 0.2f, left + 0.25f, 0.5f), score)

    @Test
    fun priorityAndOneToOneAssignment() {
        val original = tracker.update(listOf(leaf(0.10f)), 0).single()
        val nearby = tracker.update(listOf(leaf(0.10f, 0.4f), leaf(0.15f)), 100).single()
        assertEquals(original.id, nearby.id)
        assertEquals(leaf(0.15f).box, nearby.box)
        val pair = tracker.update(listOf(leaf(0.22f), leaf(0.18f)), 200)
        assertEquals(2, pair.map { it.id }.distinct().size)
    }

    @Test
    fun weakBoxesCanKeepButCannotCreateATrack() {
        assertTrue(tracker.update(listOf(leaf(0.1f, 0.2f)), 0).isEmpty())
        val id = tracker.update(listOf(leaf(0.1f)), 100).single().id
        val rescued = tracker.update(listOf(leaf(0.1f, 0.2f), leaf(0.6f, 0.2f)), 200)
        assertEquals(id, rescued.single().id)
        assertTrue(tracker.update(listOf(leaf(0.1f, 0.1f)), 300).isEmpty())
    }

    @Test
    fun predictsThroughCrossingAndIgnoresInputOrder() {
        val first = tracker.update(listOf(leaf(0.1f), leaf(0.4f)), 0)
        tracker.update(listOf(leaf(0.3f), leaf(0.2f)), 100)
        val crossed = tracker.update(listOf(leaf(0.2f), leaf(0.3f)), 200)
        assertEquals(first[0].id, crossed.single { it.box.left == 0.3f }.id)
        assertEquals(first[1].id, crossed.single { it.box.left == 0.2f }.id)
    }

    @Test
    fun shortOcclusionRetainsIdentityButNeverShowsGhosts() {
        val id = tracker.update(listOf(leaf(0.2f)), 0).single().id
        assertTrue(tracker.update(emptyList(), 900).isEmpty())
        assertEquals(setOf(id), tracker.activeIds)
        assertEquals(id, tracker.update(listOf(leaf(0.2f)), 999).single().id)
        tracker.update(emptyList(), 1_999)
        assertTrue(tracker.activeIds.isEmpty())
        assertTrue(tracker.update(listOf(leaf(0.2f)), 2_000).single().id != id)
    }

    @Test
    fun panBeyondOneBoxWidthCarriesAMissedLeafAcrossTwoSlowFrames() {
        fun scene(offset: Float) = (0..3).map {
            val top = 0.1f + it * 0.15f + it * it * 0.024f
            LeafDetection(Box(0.1f + offset, top, 0.18f + offset, top + 0.1f), 0.95f)
        }
        val first = tracker.update(scene(0f), 100L)
        val moved = tracker.update(scene(0.14f).drop(1).reversed(), 500L)
        assertEquals(first.drop(1).map { it.id }, moved.map { it.id })
        val next = tracker.update(scene(0.28f).reversed(), 900L)
        assertEquals(first.map { it.id }, next.map { it.id })
        assertEquals(scene(0.28f).map { it.box }, next.map { it.box })
    }

    @Test
    fun recoveryNeedsOneCompatibleStrongNeighbourAndExpires() {
        fun small(left: Float) = LeafDetection(Box(left, 0.1f, left + 0.1f, 0.2f), 0.9f)
        val id = tracker.update(listOf(small(0.1f)), 0).single().id
        assertTrue(tracker.update(emptyList(), 300).isEmpty())
        assertEquals(id, tracker.update(listOf(small(0.18f)), 600).single().id)
        tracker.reset()
        tracker.update(listOf(small(0.1f)), 0)
        tracker.update(emptyList(), 300)
        val ambiguous = tracker.update(listOf(small(0.02f), small(0.18f)), 600)
        assertTrue(ambiguous.none { it.id == id })
        tracker.reset()
        tracker.update(listOf(small(0.1f)), 0)
        assertTrue(tracker.update(listOf(small(0.18f).copy(score = 0.4f)), 600).isEmpty())
        assertEquals(id, tracker.update(listOf(small(0.1f)), 1_300, locked = id).single().id)
        assertTrue(tracker.update(listOf(small(0.1f)), 3_100, locked = id).single().id != id)
    }

    @Test
    fun invalidBoxesScoresAndLateCallbacksCannotStartTracks() {
        val bad = listOf(
            leaf(-0.1f),
            leaf(0.9f),
            leaf(Float.NaN),
            leaf(0.2f, Float.POSITIVE_INFINITY),
            LeafDetection(Box(0.5f, 0.3f, 0.4f, 0.8f), 1f),
        )
        assertTrue(tracker.update(bad, 200).isEmpty())
        assertTrue(tracker.update(listOf(leaf(0.1f)), 100).isEmpty())
        assertTrue(tracker.activeIds.isEmpty())
    }
}
