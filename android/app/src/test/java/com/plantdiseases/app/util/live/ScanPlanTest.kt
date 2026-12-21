package com.plantdiseases.app.util.live

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class ScanPlanTest {
    private val plan = ScanPlan()
    private val spread = SampleSpread()

    @Test
    fun peakUsesSimultaneousDetectionsAndAgesOut() {
        repeat(15) { plan.update(it * 100L, 40, 0) }
        assertEquals(40, plan.estimate)
        assertEquals(12, plan.target)
        plan.update(3_399L, 1, 0)
        assertEquals(40, plan.estimate)
        plan.update(4_400L, 5, 0)
        assertEquals(5, plan.estimate)
        assertEquals(ScanType.SAMPLE, plan.type)
        assertEquals(12, plan.target)
    }

    @Test
    fun aSingleSpikeCanRecoverButCloseUpsDoNotUndoSampleProgress() {
        plan.update(0, 5, 0)
        assertEquals(5, plan.target)
        plan.update(100, 12, 0)
        assertEquals(ScanType.SAMPLE, plan.type)
        plan.update(200, 13, 0)
        assertEquals(ScanType.SAMPLE, plan.type)
        plan.update(3_200, 9, 0)
        assertEquals(ScanType.SAMPLE, plan.type)
        plan.update(6_200, 8, 0)
        assertEquals(ScanType.SAMPLE, plan.type)
        plan.update(6_300, 14, 0)
        plan.update(10_000, 2, 1)
        assertEquals(ScanType.SAMPLE, plan.type)
    }

    private fun track(id: Int, x: Float, y: Float, world: ArWorldPoint? = null) =
        LeafTrack(id, Box(x, y, x + 0.1f, y + 0.1f), 1f, 0L, world)

    @Test
    fun offCentreThirdsAndTimeSpacingPreventOneBurstOrOneBandFinishing() {
        val tracks = listOf(track(1, 0f, 0.1f), track(2, 0f, 0.2f), track(3, 0f, 0.3f))
        val regions = spread.regions(tracks, null)
        assertEquals(listOf(0, 1, 2), tracks.map { regions.getValue(it.id).band })
        val upper = regions.getValue(1)
        assertTrue(spread.credit(1, upper, 0))
        assertFalse(spread.credit(1, upper, 1))
        assertTrue(spread.credit(2, upper, 100))
        assertFalse(spread.credit(3, upper, 2_999))
        assertEquals(1, spread.available(3_000, null))
        for (id in 3..6) assertTrue(spread.credit(id, upper, id * 3_000L))
        assertFalse(spread.credit(7, upper, 21_000))
        assertEquals(6, spread.size)
        assertTrue(spread.credit(7, regions.getValue(2), 21_000))
        assertEquals(Hint.SHOW_LOWER, spread.hint(null))
        for (id in 8..12) assertTrue(spread.credit(id, regions.getValue(3), id * 3_000L))
        assertFalse(spread.credit(13, regions.getValue(3), 39_000))
        assertEquals(12, spread.size)
        assertTrue(spread.contains(12))
    }

    @Test
    fun aFlatRowUsesHorizontalRegionsAndGuidance() {
        val row = listOf(track(1, 0.4f, 0.3f), track(2, 0.6f, 0.3f), track(3, 0.8f, 0.3f))
        val regions = spread.regions(row, null)
        assertEquals(listOf(0, 1, 2), row.map { regions.getValue(it.id).band })
        spread.credit(1, regions.getValue(1), 0)
        spread.credit(2, regions.getValue(2), 0)
        assertEquals(Hint.SHOW_RIGHT, spread.hint(null))
    }

    @Test
    fun arUsesWorldHeightAndSixAnglesEvenAcrossBothRings() {
        val tracks = listOf(
            track(1, 0f, 0.1f, ArWorldPoint(0f, -0.5f, 0f)),
            track(2, 0f, 0.2f, ArWorldPoint(0f, 0f, 0f)),
            track(3, 0f, 0.3f, ArWorldPoint(0f, 0.5f, 0f)),
        )
        val regions = spread.regions(tracks, 12)
        assertEquals(listOf(2, 1, 0), tracks.map { regions.getValue(it.id).band })
        assertTrue(spread.credit(1, regions.getValue(1), 0))
        assertTrue(spread.credit(2, regions.getValue(2), 0))
        assertEquals(Hint.MOVE_AROUND, spread.hint(0))
        assertEquals(Hint.SHOW_UPPER, spread.hint(1))
        assertFalse(spread.credit(3, SampleRegion(0, 0), 10_000))
        for (angle in 1..5) {
            assertTrue(spread.credit(2 * angle + 1, SampleRegion(0, angle), 10_000))
            assertTrue(spread.credit(2 * angle + 2, SampleRegion(2, angle + 12), 10_000))
        }
        assertEquals(12, spread.size)
    }

    @Test
    fun arWithoutDepthStillUsesTheCameraSector() {
        val region = spread.regions(listOf(track(1, 0f, 0f)), 19).getValue(1)
        assertEquals(SampleRegion(null, 19), region)
        assertEquals(7, region.angle)
        assertTrue(spread.credit(1, region, 0))
        assertEquals(1, spread.available(1, 7))
    }

    @Test
    fun creditedLeavesDoNotReserveTheLastPlaceOrStarveUncheckedLeaves() {
        val region = SampleRegion(0, null)
        spread.credit(1, region, 0)
        val seen = InspectionOption(track(1, 0f, 0f), LeafVerdict(LeafState.SEEN, 1), region)
        val fresh = InspectionOption(track(2, 0.3f, 0f), LeafVerdict(), region)
        fun choose(first: InspectionOption) =
            InspectionSlots.choose(listOf(first, fresh), 100L, spread, null).map { it.track.id }
        assertEquals(listOf(2), choose(seen))
        assertEquals(listOf(1, 2), choose(seen.copy(locked = true)))
        assertEquals(listOf(1, 2), choose(seen.copy(verdict = LeafVerdict(LeafState.UNSURE, 1))))
    }

    @Test
    fun slotsFavorFlagsThenMissingRegionsThenSizeAndSharpness() {
        val upper = SampleRegion(0, null)
        val lower = SampleRegion(2, null)
        val sharp = Quality(320, 200.0, 0.5f)
        val small = track(1, 0f, 0f)
        val large = small.copy(id = 2, box = Box(0f, 0f, 0.5f, 0.5f))
        val choices = listOf(
            InspectionOption(small, LeafVerdict(), upper, sharp),
            InspectionOption(large, LeafVerdict(), upper, sharp),
            InspectionOption(small.copy(id = 3), LeafVerdict(), lower, sharp),
            InspectionOption(large.copy(id = 4), LeafVerdict(), lower, sharp.copy(blurVariance = 1.0), 0L),
            InspectionOption(large.copy(id = 5), LeafVerdict(LeafState.HEALTHY, 2), lower, sharp),
        )
        fun ids(options: List<InspectionOption>) = InspectionSlots.choose(options, 100L, spread, null).map { it.track.id }
        assertEquals(listOf(2, 3), ids(choices))
        spread.credit(6, upper, 0)
        assertEquals(listOf(3), ids(choices))
        val flag = choices.first().copy(verdict = LeafVerdict(LeafState.UNSURE, 1))
        assertEquals(listOf(1), ids(choices.drop(1) + flag))
        spread.credit(7, lower, 0)
        assertEquals(listOf(1), ids(choices.drop(1) + flag))
        assertTrue(ids(choices).isEmpty())
    }
}
