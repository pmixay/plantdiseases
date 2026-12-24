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
    fun aViewFromAlmostAboveIsNotANewOneWhenOnlyTheAzimuthJumps() {
        fun view(time: Long, azimuth: Float, elevation: Float) =
            ledger.observe(time, healthy, sharp, false, pose = LeafPose(azimuth, 0.4f, elevationDegrees = elevation)).independentViews
        assertEquals(1, view(0, 0f, 86f))
        assertEquals(1, view(1, 120f, 86f))
        assertEquals(1, view(2, 180f, 84f))
        // 15 degrees between the two directions, whether the camera turned or rose.
        assertEquals(1, view(3, 0f, 71.1f))
        assertEquals(2, view(4, 0f, 71f))
        assertEquals(3, view(5, 90f, 60f))
    }

    @Test
    fun aLeafCutByTheFrameEdgeIsNoIndependentViewWithoutAPose() {
        fun look(time: Long, size: Int, hash: Long, complete: Boolean) =
            ledger.observe(time, healthy, sharp.copy(cropShortSidePx = size), false, hash, complete = complete)
        assertEquals(1, look(0, 249, 0L, complete = false).independentViews)
        assertEquals(1, look(1, 200, -1L, complete = false).independentViews)
        // The whole leaf from the same spot differs from its piece in size and appearance alike.
        assertEquals(1, look(2, 300, -1L, complete = true).independentViews)
        assertEquals(1, look(3, 249, 0L, complete = false).independentViews)
        assertEquals(LeafState.SEEN, ledger.verdict.state)
        assertEquals(2L, ledger.verdict.bestTimestampMs)
        assertEquals(LeafState.HEALTHY, look(4, 240, 0L, complete = true).state)
        val posed = EvidenceLedger()
        posed.observe(0, healthy, sharp, false, pose = LeafPose(0f, 1f), complete = false)
        posed.observe(1, healthy, sharp, false, pose = LeafPose(20f, 1f), complete = false)
        assertEquals(2, posed.verdict.independentViews)
    }

    @Test
    fun theWholeLeafTakesThePlaceOfAPieceButNotOfASuspicion() {
        val sick = mapOf("healthy" to 0.1f, "pests" to 0.9f)
        fun verdict(piece: Map<String, Float>, whole: Map<String, Float>) = EvidenceLedger().run {
            observe(0, piece, sharp, false, 0L, complete = false)
            observe(1, whole, sharp, false, 0L)
        }
        val found = verdict(healthy, sick)
        assertEquals(1, found.independentViews)
        assertEquals(LeafState.UNSURE, found.state)
        assertEquals(sick, found.probabilities)
        // The piece may have been a closer look.
        val kept = verdict(sick, healthy)
        assertEquals(LeafState.UNSURE, kept.state)
        assertEquals(sick, kept.probabilities)
    }

    @Test
    fun aClippedPhotoIsNeverTheSecondViewWithoutAPose() {
        fun second(firstWhole: Boolean, pose: Boolean = false) = EvidenceLedger().run {
            observe(0, healthy, sharp, false, 0L, LeafPose(0f, 1f).takeIf { pose }, complete = firstWhole)
            val size = sharp.copy(cropShortSidePx = 249)
            observe(1, healthy, size, false, -1L, LeafPose(40f, 1f).takeIf { pose }, complete = !firstWhole)
            alternateMs
        }
        // Neither the piece that follows the whole leaf nor the one the whole leaf replaced.
        assertNull(second(firstWhole = true))
        assertNull(second(firstWhole = false))
        assertEquals(1L, second(firstWhole = true, pose = true))
    }

    @Test
    fun aZoomStepAloneIsNotANewView() {
        ledger.observe(0, healthy, sharp.copy(cropShortSidePx = 200), false, 0L)
        ledger.zoom = 1.4f
        ledger.observe(1, healthy, sharp.copy(cropShortSidePx = 280), false, -1L)
        assertEquals(1, ledger.verdict.independentViews)
        ledger.observe(2, healthy, sharp.copy(cropShortSidePx = 350), false, -1L)
        assertEquals(2, ledger.verdict.independentViews)
    }

    @Test
    fun aWholePhotoAlwaysBeatsAClippedOneAndALargerOneBeatsASmallerOne() {
        val near = sharp.copy(cropShortSidePx = 448)
        ledger.observe(0, healthy, near, false, isolated = true, complete = false)
        assertFalse(ledger.hasCompletePhoto)
        ledger.observe(1, healthy, sharp.copy(cropShortSidePx = 170), false)
        assertEquals(1L, ledger.verdict.bestTimestampMs)
        assertTrue(ledger.hasCompletePhoto)
        ledger.observe(2, healthy, near, false, isolated = true, complete = false)
        assertEquals(1L, ledger.verdict.bestTimestampMs)
        ledger.observe(3, healthy, sharp, false)
        ledger.observe(4, healthy, near, false)
        assertEquals(4L, ledger.verdict.bestTimestampMs)
    }

    @Test
    fun theSecondPhotoComesFromAnotherDirectionThanTheBestOne() {
        fun look(time: Long, size: Int, azimuth: Float, stored: Boolean = true) =
            ledger.observe(time, healthy, sharp.copy(cropShortSidePx = size), false, pose = LeafPose(azimuth, 1f)) { stored }
        look(0, 300, 0f)
        look(1, 280, 5f)
        assertNull(ledger.alternateMs)
        look(2, 200, 40f)
        assertEquals(2L, ledger.alternateMs)
        look(3, 180, 80f)
        assertEquals(2L, ledger.alternateMs)
        // A better photo from the second direction takes the lead, and the old best one steps back.
        look(4, 400, 42f)
        assertEquals(4L, ledger.verdict.bestTimestampMs)
        assertEquals(0L, ledger.alternateMs)
        // A photo that could not be encoded replaces nothing.
        look(5, 440, 3f, stored = false)
        assertEquals(4L, ledger.verdict.bestTimestampMs)
        ledger.evicted(4L)
        assertNull(ledger.verdict.bestTimestampMs)
        assertNull(ledger.alternateMs)
    }

    @Test
    fun everyAcceptedObservationIsALookAndRejectedOnesAreNot() {
        ledger.observe(10, healthy, sharp, true)
        assertEquals(0, ledger.looks)
        ledger.observe(20, healthy, sharp, false)
        ledger.observe(30, healthy, sharp.copy(blurVariance = 1.0), false)
        ledger.observe(40, healthy, sharp, false)
        assertEquals(2, ledger.looks)
        assertEquals(20L, ledger.firstAcceptedMs)
        assertEquals(40L, ledger.lastAcceptedMs)
        assertEquals(1, ledger.verdict.independentViews)
    }

    @Test
    fun theTrackTemperatureSoftensTheFusedProbabilities() {
        val votes = mapOf("healthy" to 0.8f, "pests" to 0.2f)
        val soft = EvidenceLedger(temperature = 2f).observe(0, votes, sharp, false).probabilities
        // The square roots of 0.8 and 0.2, renormalized.
        assertEquals(2f / 3, soft.getValue("healthy"), 0.0001f)
        assertEquals(1f / 3, soft.getValue("pests"), 0.0001f)
        assertEquals(votes, ledger.observe(0, votes, sharp, false).probabilities)
        val sure = mapOf("healthy" to 0.99f, "pests" to 0.01f)
        assertEquals(LeafState.SEEN, EvidenceLedger().observe(0, sure, sharp, false).state)
        assertEquals(LeafState.UNSURE, EvidenceLedger(3f).observe(0, sure, sharp, false).state)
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
        assertTrue(confirmed.finished)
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
        assertTrue(ledger.verdict.finished)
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
        ledger.observe(7, healthy, sharp, false, pose = LeafPose(Float.NaN, 1f))
        assertEquals(LeafVerdict(), ledger.verdict)
        val result = ledger.observe(8, healthy, sharp, false, pose = LeafPose(0f, 1f))
        ledger.observe(7, healthy, sharp, false, pose = LeafPose(30f, 1f))
        ledger.observe(9, mapOf("healthy" to 1f), sharp, false, pose = LeafPose(40f, 1f))
        assertEquals(result, ledger.verdict)
    }
}
