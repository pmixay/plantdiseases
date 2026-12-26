package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class InspectionSlotsTest {
    private val sharp = Quality(320, 200.0, 0.5f)
    private val small = sharp.copy(cropShortSidePx = 100)

    private fun leaf(id: Int, side: Float = 0.1f) = InspectionOption(LeafTrack(id, Box(0f, 0f, side, side), 1f, 0L))

    private fun ids(vararg options: InspectionOption, now: Long = 1_000L, still: Boolean = false) =
        InspectionSlots.choose(options.toList(), now, still).map { it.track.id }

    @Test
    fun tappedThenNewThenTheOneThatWaitedLongest() {
        val tapped = leaf(1).copy(locked = true, quality = small, attemptedMs = 990L)
        val recent = leaf(2).copy(quality = sharp, attemptedMs = 900L)
        val waited = leaf(3).copy(quality = sharp, attemptedMs = 500L)
        assertEquals(listOf(1, 4), ids(recent, waited, leaf(4), tapped))
        assertEquals(listOf(3, 2), ids(recent, waited))
        assertEquals(listOf(6, 5), ids(leaf(5), leaf(6, 0.3f)))
    }

    @Test
    fun aSmallLeafIsNotMeasuredInEveryUpdateAndGivesWayToLargerOnes() {
        val tiny = leaf(1).copy(quality = small, attemptedMs = 800L)
        assertTrue(ids(tiny).isEmpty())
        assertEquals(listOf(1), ids(tiny, now = 1_100L))
        val seen = leaf(2).copy(quality = sharp, attemptedMs = 900L)
        assertEquals(listOf(2, 1), ids(tiny.copy(attemptedMs = 100L), seen))
    }

    @Test
    fun aBetterPhotoNeverTakesThePlaceOfANewLeaf() {
        val done = leaf(1).copy(collected = true, quality = sharp, attemptedMs = 300L)
        assertEquals(listOf(2, 3), ids(done, leaf(2), leaf(3)))
        assertEquals(listOf(2, 1), ids(done, leaf(2)))
        assertEquals(listOf(1), ids(done, done.copy(track = leaf(4).track, attemptedMs = 301L)))
        assertTrue(ids(done, now = 999L).isEmpty())
    }

    @Test
    fun aSideInViewGoesAfterAFirstLookAndBeforeASecondOne() {
        val side = leaf(1).copy(collected = true, quality = sharp, attemptedMs = 100L, partial = true, turned = true)
        val sick = side.copy(track = leaf(2).track, suspicious = true, attemptedMs = 700L)
        val failed = leaf(3).copy(quality = sharp.copy(blurVariance = 1.0), attemptedMs = 100L)
        assertEquals(listOf(4, 2), ids(side, sick, failed, leaf(4)))
        assertEquals(listOf(2, 1), ids(failed, side, sick))
        assertEquals(listOf(1, 3), ids(failed, side))
        // A blurred try is not repeated in the next update.
        assertEquals(listOf(3), ids(failed, side.copy(attemptedMs = 850L)))
        assertEquals(listOf(5, 2), ids(side, sick, leaf(5).copy(locked = true, attemptedMs = 990L)))
    }

    @Test
    fun aLeafWithoutAllItsSidesIsLookedAtBeforeAFinishedOne() {
        val done = leaf(1).copy(collected = true, quality = sharp, attemptedMs = 100L)
        val partial = leaf(2).copy(collected = true, quality = sharp, attemptedMs = 200L, partial = true)
        assertEquals(listOf(2), ids(done, partial))
    }

    @Test
    fun aStillLooksAtEveryOpenLeafUpToTwelve() {
        val many = Array(20) { leaf(it + 1).copy(quality = small, attemptedMs = 999L) }
        assertEquals(12, ids(*many, still = true).size)
        assertTrue(ids(leaf(1).copy(collected = true), still = true).isEmpty())
    }
}
