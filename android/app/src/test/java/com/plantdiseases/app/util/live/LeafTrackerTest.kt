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

    /** The camera was measured and did not move. */
    private val still = FrameShift()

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
        assertTrue(tracker.update(emptyList(), 900, shift = still).isEmpty())
        assertEquals(setOf(id), tracker.activeIds)
        assertEquals(id, tracker.update(listOf(leaf(0.2f)), 999, shift = still).single().id)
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
        assertTrue(tracker.update(emptyList(), 100).isEmpty())
        assertEquals(id, tracker.update(listOf(small(0.18f)), 240).single().id)
        tracker.reset()
        tracker.update(listOf(small(0.1f)), 0)
        tracker.update(emptyList(), 100)
        val ambiguous = tracker.update(listOf(small(0.02f), small(0.18f)), 240)
        assertTrue(ambiguous.none { it.id == id })
        tracker.reset()
        tracker.update(listOf(small(0.1f)), 0)
        assertTrue(tracker.update(listOf(small(0.18f).copy(score = 0.4f)), 240).isEmpty())
        assertEquals(id, tracker.update(listOf(small(0.1f)), 1_300, locked = id).single().id)
        assertTrue(tracker.update(listOf(small(0.1f)), 3_100, locked = id).single().id != id)
    }

    @Test
    fun anExtendedLockNeedsStrongUniqueOverlapAndReleaseRestoresNormalExpiry() {
        val first = tracker.update(listOf(leaf(0.3f)), 0).single()
        assertTrue(tracker.update(listOf(leaf(0.3f, 0.4f)), 1_000, locked = first.id).isEmpty())
        val pair = tracker.update(listOf(leaf(0.2f), leaf(0.4f)), 1_200, locked = first.id)
        assertTrue(pair.none { it.id == first.id })
        assertTrue(first.id in tracker.activeIds)
        tracker.update(emptyList(), 1_201)
        assertTrue(first.id !in tracker.activeIds)
    }

    @Test
    fun aStoppedPanCannotMoveTheLockOntoTheNextLeaf() {
        fun scene(offset: Float) = listOf(0.125f, 0.25f).map {
            LeafDetection(Box(it + offset, 0.2f, it + offset + 0.1f, 0.4f), 1f)
        }
        tracker.update(scene(0f), 0)
        val panned = tracker.update(scene(0.125f), 100, locked = 1)
        val still = tracker.update(scene(0.125f).reversed(), 200, locked = 1)
        assertEquals(listOf(1, 2), still.map { it.id })
        assertEquals(panned.map { it.box }, still.map { it.box })
    }

    @Test
    fun anAlreadyMatchedNeighbourCannotBlockUniqueRecovery() {
        fun small(left: Float) = LeafDetection(Box(left, 0.1f, left + 0.1f, 0.2f), 0.9f)
        val first = tracker.update(listOf(small(0.1f), small(0.25f)), 0)
        tracker.update(emptyList(), 100)
        val next = tracker.update(listOf(small(0.25f), small(0.175f)), 200)
        assertEquals(first.map { it.id }, next.map { it.id })
        assertEquals(small(0.175f).box, next.first().box)
    }

    @Test
    fun aMissedLeafKeepsItsIdWhenAStillCameraFindsItsNeighbour() {
        fun leaf(left: Float, top: Float) = LeafDetection(Box(left, top, left + 0.14f, top + 0.2f), 0.9f)
        val missed = leaf(0.10f, 0.1f)
        val neighbour = leaf(0.21f, 0.1f)
        val others = listOf(leaf(0.5f, 0.1f), leaf(0.1f, 0.6f), leaf(0.6f, 0.65f))
        // Measured in the picture, or voted by the three leaves that stay where they are.
        for (shift in listOf(still, null)) {
            tracker.reset()
            assertEquals(1, tracker.update(listOf(missed) + others, 0, shift = shift).first().id)
            val second = tracker.update(listOf(neighbour) + others, 100, shift = shift)
            assertEquals(5, second.single { it.box == neighbour.box }.id)
            val third = tracker.update(listOf(missed, neighbour) + others, 200, shift = shift)
            assertEquals(1, third.single { it.box == missed.box }.id)
            assertEquals(5, third.single { it.box == neighbour.box }.id)
        }
    }

    @Test
    fun aSmallErrorOfTheMeasuredMoveIsForgiven() {
        fun tiny(left: Float) = LeafDetection(Box(left, 0.1f, left + 0.06f, 0.16f), 0.9f)
        val id = tracker.update(listOf(tiny(0.1f)), 0).single().id
        assertEquals(id, tracker.update(listOf(tiny(0.35f)), 100, shift = FrameShift(dx = 0.2f)).single().id)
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

    @Test
    fun aMeasuredMoveKeepsALoneLeafThatJumpedOverItsOwnWidth() {
        val id = tracker.update(listOf(leaf(0.1f)), 0).single().id
        val move = FrameShift(dx = 0.4f)
        assertEquals(id, tracker.update(listOf(leaf(0.5f)), 100, shift = move).single().id)
        assertTrue(tracker.update(listOf(leaf(0.1f)), 200).single().id != id)
    }

    @Test
    fun aLeafInTheSamePlaceAfterAnUnknownMoveIsAnotherLeaf() {
        val id = tracker.update(listOf(leaf(0.2f)), 0).single().id
        assertEquals("a moment is too short to swing away", id, tracker.update(listOf(leaf(0.2f)), 250).single().id)
        tracker.update(emptyList(), 400)
        assertTrue(tracker.update(listOf(leaf(0.2f)), 600).single().id != id)
        tracker.reset()
        tracker.update(listOf(leaf(0.2f)), 0)
        tracker.update(emptyList(), 400, locked = 1)
        assertEquals("a tapped leaf is waited for", 1, tracker.update(listOf(leaf(0.2f)), 600, locked = 1).single().id)
    }

    @Test
    fun aMissedLeafMovesWithTheCameraForAMomentAndNeverCountsAsSeen() {
        val id = tracker.update(listOf(leaf(0.1f)), 0).single().id
        assertTrue(tracker.held(0).isEmpty())
        assertTrue(tracker.update(emptyList(), 200, shift = FrameShift(dx = 0.1f)).isEmpty())
        assertTrue(tracker.update(emptyList(), 400, shift = FrameShift(dx = 0.1f)).isEmpty())
        val held = tracker.held(400).single()
        assertEquals(id, held.id)
        assertEquals(0L, held.lastSeenMs)
        assertEquals(0.3f, held.box.left, 0.0001f)
        assertEquals(id, tracker.update(listOf(leaf(0.3f)), 500, shift = FrameShift()).single().id)
        assertTrue(tracker.held(500).isEmpty())
        tracker.update(emptyList(), 1_000, shift = FrameShift())
        assertEquals(1, tracker.held(1_000).size)
        tracker.update(emptyList(), 1_150, shift = FrameShift())
        assertTrue(tracker.held(1_150).isEmpty())
    }

    @Test
    fun aLeafThatLeftTheViewOrLostTheCameraIsNotHeld() {
        tracker.update(listOf(leaf(0.1f)), 0)
        tracker.update(emptyList(), 100, shift = FrameShift(dx = -0.3f))
        assertTrue(tracker.held(100).isEmpty())
        tracker.reset()
        tracker.update(listOf(leaf(0.1f)), 0)
        tracker.update(emptyList(), 200)
        assertEquals(1, tracker.held(200).size)
        tracker.update(emptyList(), 300)
        assertTrue(tracker.held(300).isEmpty())
    }

    @Test
    fun aStillRightBehindTheVideoKeepsIdsAndDoesNotInventASpeed() {
        val id = tracker.update(listOf(leaf(0.2f)), 0).single().id
        assertEquals(id, tracker.update(listOf(leaf(0.21f)), 1, shift = FrameShift()).single().id)
        tracker.update(emptyList(), 100)
        assertEquals(0.21f, tracker.held(100).single().box.left, 0.0001f)
        assertEquals(id, tracker.update(listOf(leaf(0.21f)), 150).single().id)
    }

    @Test
    fun onlyTheVisiblePartOfABoxCounts() {
        val box = Box(-0.1f, 0.2f, 0.3f, 0.6f)
        assertEquals(Box(0f, 0.2f, 0.3f, 0.6f), box.inView(0.7f))
        assertEquals(null, box.inView(0.8f))
        assertEquals(null, Box(1.1f, 0.2f, 1.3f, 0.6f).inView(0f))
    }
}
