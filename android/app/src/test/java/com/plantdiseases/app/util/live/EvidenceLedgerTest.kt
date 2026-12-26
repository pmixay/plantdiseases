package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EvidenceLedgerTest {
    private val ledger = EvidenceLedger()
    private val sharp = Quality(320, 200.0, 0.5f)
    private val healthy = mapOf("healthy" to 0.95f, "pests" to 0.05f)

    @Test
    fun repeatedFramesOnlyImproveTheBestFrame() {
        ledger.observe(0, healthy, sharp.copy(cropShortSidePx = 160), false, 1L)
        repeat(90) {
            ledger.observe(it + 1L, mapOf("healthy" to 0.1f, "pests" to 0.9f), sharp, false, 1L)
        }
        assertEquals(1L, ledger.verdict.bestTimestampMs)
        assertEquals(1, ledger.verdict.independentViews)
        assertEquals(healthy, ledger.verdict.probabilities)
        assertEquals(LeafState.SEEN, ledger.verdict.state)
    }

    @Test
    fun needsBothScaleAndAppearanceChangeAgainstAllPreviousViews() {
        val small = sharp.copy(cropShortSidePx = 200)
        ledger.observe(0, healthy, small, false, 0L)
        ledger.observe(1, healthy, small, false, -1L)
        ledger.observe(2, healthy, sharp, false, 3L)
        assertEquals(1, ledger.verdict.independentViews)
        ledger.observe(3, healthy, sharp, false, -1L)
        ledger.observe(4, healthy, small, false, 0L)
        assertEquals(2, ledger.verdict.independentViews)
        assertEquals(LeafState.HEALTHY, ledger.verdict.state)
    }

    @Test
    fun missingAppearanceOrPoseNeverAddsVotes() {
        ledger.observe(0, healthy, sharp, false)
        ledger.observe(1, healthy, sharp.copy(cropShortSidePx = 200), false)
        assertEquals(1, ledger.verdict.independentViews)
    }

    @Test
    fun arHandlesWraparoundAndDistanceChanges() {
        ledger.observe(0, healthy, sharp, false, pose = LeafPose(358f, 1f))
        ledger.observe(1, healthy, sharp, false, pose = LeafPose(2f, 1f))
        assertEquals(1, ledger.verdict.independentViews)
        ledger.observe(2, healthy, sharp, false, pose = LeafPose(13f, 1f))
        ledger.observe(3, healthy, sharp, false, pose = LeafPose(8f, 1.25f))
        assertEquals(3, ledger.verdict.independentViews)
    }

    @Test
    fun aTremorAboveALeafIsNoNewDirection() {
        fun above(azimuth: Float) = LeafPose(azimuth, 1f, elevationDegrees = 85f)
        for (step in 0..3) ledger.observe(step.toLong(), healthy, sharp, false, pose = above(step * 90f))
        assertEquals(1, ledger.verdict.independentViews)
        ledger.observe(4, healthy, sharp, false, pose = LeafPose(0f, 1f, elevationDegrees = 65f))
        assertEquals(2, ledger.verdict.independentViews)
    }

    @Test
    fun theTrackTemperatureSoftensTheMean() {
        val soft = EvidenceLedger(2f).observe(0, healthy, sharp, false)
        assertEquals(0.8134f, soft.probabilities.getValue("healthy"), 0.0001f)
        assertEquals(1f, soft.probabilities.values.sum(), 0.0001f)
        assertEquals(LeafState.UNSURE, soft.state)
        val plain = ledger.observe(0, healthy, sharp, false)
        assertEquals(healthy, plain.probabilities)
        assertEquals(LeafState.SEEN, plain.state)
    }

    @Test
    fun lowerQualityGetsLessWeightAndDiseaseNeverTurnsRed() {
        ledger.observe(0, healthy, sharp.copy(cropShortSidePx = 160), false, 0L)
        val disease = mapOf("healthy" to 0.05f, "pests" to 0.95f)
        val result = ledger.observe(1, disease, sharp, false, -1L)
        assertEquals(0.65f, result.probabilities.getValue("pests"), 0.0001f)
        assertEquals(LeafState.UNSURE, result.state)
        assertEquals(1L, result.bestTimestampMs)
    }

    @Test
    fun onlyAcceptedConfirmationOfTheSelectedFrameCanTurnRed() {
        assertEquals(LeafVerdict(), ledger.confirmServer(diseased = true))
        val disease = mapOf("healthy" to 0.01f, "pests" to 0.99f)
        ledger.observe(0, disease, sharp.copy(cropShortSidePx = 180), false, 1L)
        val local = ledger.observe(1, disease, sharp, false, 1L)
        assertFalse(local.serverConfirmed)
        assertEquals(LeafState.UNSURE, local.state)
        assertEquals(local, ledger.confirmServer(diseased = true, submittedTimestampMs = 0L))
        val confirmed = ledger.confirmServer(diseased = true, submittedTimestampMs = 1L)
        assertEquals(LeafState.DISEASED, confirmed.state)
        assertTrue(confirmed.serverConfirmed)
        assertEquals(confirmed, ledger.observe(2, healthy, sharp, false, -1L))
        assertEquals(confirmed, ledger.confirmServer(diseased = false))
    }

    @Test
    fun acceptedHealthyConfirmationSupersedesAnUncertainView() {
        val disease = mapOf("healthy" to 0.01f, "pests" to 0.99f)
        ledger.observe(0, disease, sharp, false)
        val confirmed = ledger.confirmServer(diseased = false)
        assertEquals(LeafState.HEALTHY, confirmed.state)
        assertTrue(confirmed.serverConfirmed)
        assertEquals(disease, confirmed.probabilities)
    }

    @Test(expected = IllegalArgumentException::class)
    fun cannotConstructAnUnconfirmedRedVerdict() {
        LeafVerdict(LeafState.DISEASED)
    }

    @Test
    fun uncertainAfterFourViewsAndBoundedThere() {
        val disease = mapOf("healthy" to 0.01f, "pests" to 0.99f)
        repeat(12) {
            ledger.observe(it.toLong(), disease, sharp, false, pose = LeafPose(it * 20f, 1f))
        }
        assertEquals(4, ledger.verdict.independentViews)
        assertEquals(LeafState.UNSURE, ledger.verdict.state)
    }

    @Test
    fun greenOutlineHasHysteresisAndDropsOnDisagreement() {
        fun observe(i: Int, p: Float): LeafState {
            val vector = mapOf("healthy" to p, "pests" to (1f - p) / 2f, "leaf_spot" to (1f - p) / 2f)
            return ledger.observe(i.toLong(), vector, sharp, false, pose = LeafPose(i * 30f, 1f)).state
        }
        assertEquals(LeafState.SEEN, observe(0, 0.95f))
        assertEquals(LeafState.HEALTHY, observe(1, 0.95f))
        assertEquals(LeafState.HEALTHY, observe(2, 0.65f))
        assertEquals(LeafState.UNSURE, observe(3, 0.01f))
    }

    @Test
    fun ignoresRejectionsMalformedVectorsChangedHeadsAndLateCallbacks() {
        ledger.observe(0, healthy, sharp, true)
        ledger.observe(1, mapOf("not_a_plant" to 1f), sharp, false)
        ledger.observe(2, mapOf("pests" to Float.NaN), sharp, false)
        ledger.observe(3, mapOf("healthy" to 0.9f), sharp, false)
        ledger.observe(4, healthy, sharp.copy(cropShortSidePx = 159), false)
        ledger.observe(5, healthy, sharp.copy(blurVariance = 49.99), false)
        ledger.observe(6, healthy, sharp.copy(exposure = 0.03f), false)
        assertEquals(LeafVerdict(), ledger.verdict)
        val result = ledger.observe(8, healthy, sharp, false, pose = LeafPose(0f, 1f))
        ledger.observe(7, healthy, sharp, false, pose = LeafPose(30f, 1f))
        ledger.observe(9, mapOf("healthy" to 1f), sharp, false, pose = LeafPose(40f, 1f))
        assertEquals(result, ledger.verdict)
    }

    @Test
    fun aBrokenPoseCountsAsAMissingOne() {
        ledger.observe(0, healthy, sharp, false, pose = LeafPose(Float.NaN, 1f))
        assertEquals(1, ledger.verdict.independentViews)
        ledger.observe(1, healthy, sharp, false, pose = LeafPose(90f, 1f))
        assertEquals(1, ledger.verdict.independentViews)
    }

    @Test
    fun anUnclearPhotoHasNoVoteAndGivesWayToAClearOne() {
        val unclear = ledger.observeUnclear(0, sharp)
        assertEquals(LeafState.SCANNING, unclear.state)
        assertEquals(0, unclear.independentViews)
        assertEquals(0L, unclear.bestTimestampMs)
        ledger.observe(1, healthy, sharp.copy(cropShortSidePx = 160), false)
        assertEquals(1L, ledger.verdict.bestTimestampMs)
        assertEquals(1L, ledger.observeUnclear(2, sharp).bestTimestampMs)
        assertNull(EvidenceLedger().observeUnclear(0, sharp.copy(cropShortSidePx = 159)).bestTimestampMs)
    }

    @Test
    fun aPhotoIsReplacedOnlyForAVisibleGainAndOnlyWhenItWasStored() {
        ledger.observe(0, healthy, sharp.copy(cropShortSidePx = 240), false)
        ledger.observe(1, healthy, sharp.copy(cropShortSidePx = 250), false) { error("not worth a new photo") }
        ledger.observe(2, healthy, sharp, false) { false }
        assertEquals(0L, ledger.verdict.bestTimestampMs)
        ledger.observe(3, healthy, sharp, false) { true }
        assertEquals(3L, ledger.verdict.bestTimestampMs)
    }

    @Test
    fun riskIsTheStrongestDiseaseClass() {
        assertEquals(0.05f, EvidenceLedger.risk(healthy), 0f)
        assertEquals(0f, EvidenceLedger.risk(mapOf("healthy" to 0.2f, "not_a_plant" to 0.5f, "unknown" to 0.3f)), 0f)
        assertEquals(0f, EvidenceLedger.risk(emptyMap()), 0f)
    }
}
