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
class InspectionSlotsTest {
    private val spread = SampleSpread()
    private val upper = SampleRegion(0, null)
    private val lower = SampleRegion(2, null)
    private val sharp = Quality(320, 200.0, 0.5f)
    private val small = LeafTrack(1, Box(0f, 0f, 0.1f, 0.1f), 1f, 0L)
    private val large = LeafTrack(2, Box(0f, 0f, 0.5f, 0.5f), 1f, 0L)

    private fun List<InspectionOption>.ids() = map { it.track.id }

    @Test
    fun creditedLeavesDoNotReserveTheLastPlaceOrStarveUncheckedLeaves() {
        spread.credit(1, upper, 0)
        val seen = InspectionOption(small, LeafVerdict(LeafState.SEEN, 1), upper)
        val fresh = InspectionOption(small.copy(id = 2), LeafVerdict(), upper)
        fun choose(first: InspectionOption) = InspectionSlots.choose(listOf(first, fresh), 100L, spread, null).ids()
        assertEquals(listOf(2), choose(seen))
        assertEquals(listOf(1, 2), choose(seen.copy(locked = true)))
        assertEquals(listOf(1, 2), choose(seen.copy(verdict = LeafVerdict(LeafState.UNSURE, 1))))
    }

    @Test
    fun slotsFavorFlagsThenMissingRegionsThenSizeAndSharpness() {
        val choices = listOf(
            InspectionOption(small, LeafVerdict(), upper, sharp),
            InspectionOption(large, LeafVerdict(), upper, sharp),
            InspectionOption(small.copy(id = 3), LeafVerdict(), lower, sharp),
            InspectionOption(large.copy(id = 4), LeafVerdict(), lower, sharp.copy(blurVariance = 1.0), 0L),
            InspectionOption(large.copy(id = 5), LeafVerdict(LeafState.HEALTHY, 2), lower, sharp),
        )
        fun ids(options: List<InspectionOption>) = InspectionSlots.choose(options, 100L, spread, null).ids()
        assertEquals(listOf(2, 3), ids(choices))
        spread.credit(6, upper, 0)
        assertEquals(listOf(3), ids(choices))
        val flag = choices.first().copy(verdict = LeafVerdict(LeafState.UNSURE, 1))
        assertEquals(listOf(1), ids(choices.drop(1) + flag))
        spread.credit(7, lower, 0)
        assertEquals(listOf(1), ids(choices.drop(1) + flag))
        assertTrue(ids(choices).isEmpty())
    }

    @Test
    fun largeObjectsThatAquaAlwaysRefusesCannotStarveSmallerLeaves() {
        val tracks = listOf(large.copy(id = 1), large.copy(id = 2)) + (3..5).map { small.copy(id = it) }
        val looks = mutableMapOf<Int, MutableList<Long>>()
        for (now in 0L..1_000L step 100L) {
            val options = tracks.map { track ->
                val last = looks[track.id]?.last()
                InspectionOption(track, LeafVerdict(), null, last?.let { sharp }, last, rejected = last != null && track.id <= 2)
            }
            InspectionSlots.choose(options, now, null, null).ids().forEach { looks.getOrPut(it) { mutableListOf() }.add(now) }
        }
        assertEquals(listOf(0L), looks.getValue(1))
        assertEquals(listOf(0L), looks.getValue(2))
        for (id in 3..5) assertTrue(looks.getValue(id).size >= 5)
    }

    @Test
    fun aRefusedLookWaitsBehindTheOthersAndThenGetsAnother() {
        val refused = InspectionOption(large, LeafVerdict(), quality = sharp, attempted = 0L, rejected = true)
        val leaf = InspectionOption(small, LeafVerdict(), quality = sharp, attempted = 500L)
        assertEquals(listOf(1), InspectionSlots.choose(listOf(refused, leaf), 599L, null, null, limit = 1).ids())
        assertEquals(listOf(1, 2), InspectionSlots.choose(listOf(refused, leaf), 600L, null, null).ids())
        val flagged = refused.copy(verdict = LeafVerdict(LeafState.UNSURE, 1))
        assertEquals(listOf(1), InspectionSlots.choose(listOf(flagged, leaf), 599L, null, null, limit = 1).ids())
        assertEquals(listOf(2), InspectionSlots.choose(listOf(flagged, leaf), 600L, null, null, limit = 1).ids())
        // A look that gave a vote needs no pause.
        val clear = flagged.copy(rejected = false)
        assertEquals(listOf(2), InspectionSlots.choose(listOf(clear, leaf), 100L, null, null, limit = 1).ids())
    }

    @Test
    fun aSecondViewOnlyTakesASparePlaceAtTheRetryPace() {
        val waiting = InspectionOption(small, LeafVerdict(), quality = sharp)
        val settled = InspectionOption(large, LeafVerdict(LeafState.HEALTHY, 2), quality = sharp, attempted = 0L, optional = true)
        fun ids(now: Long, limit: Int) = InspectionSlots.choose(listOf(settled, waiting), now, null, null, limit).ids()
        assertEquals(listOf(1), ids(599, 2))
        assertEquals(listOf(1, 2), ids(600, 2))
        assertEquals(listOf(1), ids(600, 1))
        // Enough looks behind it: a suspicious leaf that only waits for time does not push the others back.
        val ready = settled.copy(verdict = LeafVerdict(LeafState.UNSURE, 1), settled = false)
        assertEquals(listOf(1), InspectionSlots.choose(listOf(ready, waiting), 599L, null, null).ids())
    }
}
