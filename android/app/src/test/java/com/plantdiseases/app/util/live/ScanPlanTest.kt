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
class ScanPlanTest {
    private val plan = ScanPlan()
    private val spread = SampleSpread()
    private val bands = LeafBands()

    @Test
    fun peakUsesSimultaneousDetectionsAndAgesOut() {
        repeat(15) { plan.update(it * 100L, 40, 0) }
        assertEquals(40, plan.estimate)
        assertEquals(8, plan.target)
        plan.update(4_399L, 1, 0)
        assertEquals(40, plan.estimate)
        plan.update(4_400L, 5, 1)
        assertEquals(5, plan.estimate)
        // A credited leaf keeps the sample through a close look at a few leaves.
        assertEquals(ScanType.SAMPLE, plan.type)
        assertEquals(8, plan.target)
    }

    @Test
    fun oneSpikeIsNotADensePlantButTwoDenseViewsWithinTheWindowAre() {
        plan.update(0, 8, 0)
        plan.update(100, 12, 0)
        assertEquals(ScanType.LEAF_BY_LEAF, plan.type)
        assertEquals(12, plan.target)
        plan.update(3_100, 9, 0)
        assertEquals(ScanType.LEAF_BY_LEAF, plan.type)
        plan.update(3_200, 9, 0)
        assertEquals(ScanType.SAMPLE, plan.type)
        assertEquals(8, plan.target)
    }

    @Test
    fun aSampleFollowsAPlantWithoutMoreLeavesAndGivesUpBelowTheExit() {
        plan.update(0, 9, 0)
        plan.update(100, 9, 0)
        plan.update(3_200, 7, 1)
        assertEquals(7, plan.target)
        plan.update(6_300, 7, 8)
        assertEquals(8, plan.target)
        val unconfirmed = ScanPlan()
        unconfirmed.update(0, 9, 0)
        unconfirmed.update(100, 9, 0)
        unconfirmed.update(3_100, 7, 0)
        assertEquals(ScanType.SAMPLE, unconfirmed.type)
        unconfirmed.update(6_100, 6, 0)
        assertEquals(ScanType.LEAF_BY_LEAF, unconfirmed.type)
        assertEquals(6, unconfirmed.target)
    }

    @Test
    fun aSkippedObjectLeavesTheGoalAtOnce() {
        plan.update(0, 5, 0)
        plan.skipped()
        assertEquals(4, plan.target)
        plan.update(100, 4, 0)
        assertEquals(4, plan.target)
        plan.update(200, 5, 0)
        assertEquals(5, plan.target)
    }

    private fun track(id: Int, x: Float, y: Float, world: ArWorldPoint? = null, stable: Boolean = world != null) =
        LeafTrack(id, Box(x, y, x + 0.1f, y + 0.1f), 1f, 0L, world, stable)

    private fun regions(tracks: List<LeafTrack>, sector: Int? = null): Map<Int, SampleRegion> {
        bands.update(tracks, 0, sector != null)
        return spread.regions(tracks, sector, bands)
    }

    @Test
    fun offCentreThirdsAndTimeSpacingPreventOneBurstOrOneBandFinishing() {
        val tracks = listOf(track(11, 0f, 0.1f), track(12, 0f, 0.2f), track(13, 0f, 0.3f))
        val regions = regions(tracks)
        assertEquals(listOf(0, 1, 2), tracks.map { regions.getValue(it.id).band })
        assertEquals(listOf(0, 1, 2), tracks.map { bands.of(it) })
        val upper = regions.getValue(11)
        assertTrue(spread.credit(1, upper, 0))
        assertFalse(spread.credit(1, upper, 1))
        assertTrue(spread.credit(2, upper, 100))
        assertFalse(spread.credit(3, upper, 1_499))
        assertEquals(1, spread.available(1_500, null))
        for (id in 3..4) assertTrue(spread.credit(id, upper, id * 1_500L))
        assertFalse(spread.credit(5, upper, 10_000))
        assertEquals(4, spread.size)
        assertTrue(spread.credit(5, regions.getValue(12), 10_000))
        assertEquals(Hint.SHOW_LOWER, spread.hint(null))
        for (id in 6..8) assertTrue(spread.credit(id, regions.getValue(13), id * 2_000L))
        assertFalse(spread.credit(9, regions.getValue(13), 39_000))
        assertEquals(8, spread.size)
        assertEquals(Hint.KEEP_GOING, spread.hint(null))
        assertTrue(spread.contains(8))
    }

    @Test
    fun aFullBandGivesWayWhenNoOtherBandHasAnUncheckedLeafInView() {
        val bottom = track(20, 0f, 0.8f)
        val tracks = (1..6).map { track(it, it * 0.1f, 0.1f) } + bottom
        val upper = regions(tracks).getValue(1)
        for (id in 1..4) assertTrue(spread.credit(id, upper, id * 2_000L))
        regions(tracks)
        assertEquals(0, spread.remaining(upper))
        assertTrue(spread.credit(20, regions(tracks).getValue(20), 20_000))
        regions(tracks)
        assertEquals(3, spread.remaining(upper))
        assertTrue(spread.credit(5, upper, 30_000))
    }

    @Test
    fun aFlatRowUsesHorizontalRegionsAndGuidance() {
        val row = listOf(track(1, 0.4f, 0.3f), track(2, 0.6f, 0.3f), track(3, 0.8f, 0.3f))
        val regions = regions(row)
        assertEquals(listOf(0, 1, 2), row.map { regions.getValue(it.id).band })
        // It is no height, so the result page must not call it upper or lower.
        assertNull(bands.of(row.first()))
        spread.credit(1, regions.getValue(1), 0)
        spread.credit(2, regions.getValue(2), 0)
        assertEquals(Hint.SHOW_RIGHT, spread.hint(null))
    }

    @Test
    fun arUsesWorldHeightAndThreeAnglesFillTheSampleAcrossBothRings() {
        val tracks = listOf(
            track(1, 0f, 0.1f, ArWorldPoint(0f, -0.5f, 0f)),
            track(2, 0f, 0.2f, ArWorldPoint(0f, 0f, 0f)),
            track(3, 0f, 0.3f, ArWorldPoint(0f, 0.5f, 0f)),
        )
        val regions = regions(tracks, 12)
        assertEquals(listOf(2, 1, 0), tracks.map { regions.getValue(it.id).band })
        assertTrue(spread.credit(1, regions.getValue(1), 0))
        assertTrue(spread.credit(2, regions.getValue(2), 0))
        assertEquals(Hint.SHOW_UPPER, spread.hint(0))
        assertTrue(spread.credit(3, regions.getValue(3), 0))
        assertEquals(Hint.MOVE_AROUND, spread.hint(0))
        assertEquals(Hint.KEEP_GOING, spread.hint(1))
        assertFalse(spread.credit(4, SampleRegion(0, 0), 10_000))
        val rest = listOf(SampleRegion(0, 1), SampleRegion(1, 13), SampleRegion(2, 1), SampleRegion(0, 2), SampleRegion(1, 14))
        rest.forEachIndexed { index, region -> assertTrue(spread.credit(4 + index, region, 10_000)) }
        assertEquals(8, spread.size)
    }

    @Test
    fun oneWrongDepthReadingCannotPutTheWholePlantIntoOneBand() {
        val heights = listOf(0.80f, 0.85f, 0.95f, 1.05f, 1.15f)
        val plant = heights.mapIndexed { index, y -> track(index + 1, 0f, 0f, ArWorldPoint(0f, y, 0f)) }
        val floor = track(6, 0f, 0f, ArWorldPoint(0f, 0f, 0f))
        val noise = track(7, 0f, 0f, ArWorldPoint(0f, -9f, 0f), stable = false)
        bands.update(plant + floor + noise, 0, true)
        assertEquals(listOf(2, 2, 1, 0, 0), plant.map { bands.of(it) })
        assertNull(bands.of(track(8, 0f, 0f)))
    }

    @Test
    fun heightsOfLeavesThatLeftThePictureAreForgotten() {
        val plant = (1..5).map { track(it, 0f, 0f, ArWorldPoint(0f, 0.7f + it * 0.1f, 0f)) }
        val floor = (6..8).map { track(it, 0f, 0f, ArWorldPoint(0f, 0f, 0f)) }
        bands.update(plant + floor, 0, true)
        bands.update(plant, 4_999, true)
        assertEquals(0, bands.of(plant.first()))
        bands.update(plant, 5_000, true)
        assertEquals(2, bands.of(plant.first()))
    }

    @Test
    fun arWithoutDepthStillUsesTheCameraSector() {
        val region = regions(listOf(track(1, 0f, 0f)), 19).getValue(1)
        assertEquals(SampleRegion(null, 19), region)
        assertEquals(7, region.angle)
        assertTrue(spread.credit(1, region, 0))
        assertEquals(2, spread.available(1, 7))
    }
}
