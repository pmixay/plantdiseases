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
class GuidanceTest {
    private val sharp = Quality(160, 50.0, 0.5f)
    private val unsure = LeafVerdict(LeafState.UNSURE, 1, mapOf("healthy" to 0.6f, "pests" to 0.4f))

    @Test
    fun previewAndCropShareLightingBoundaries() {
        assertEquals(Hint.MORE_LIGHT, Guidance.lightingHint(44f / 255f))
        assertNull(Guidance.lightingHint(45f / 255f))
        assertNull(Guidance.lightingHint(225f / 255f))
        assertEquals(Hint.REDUCE_GLARE, Guidance.lightingHint(226f / 255f))
        for (luma in 0..255) {
            val exposure = luma / 255f
            assertEquals(Guidance.lightingHint(exposure) == null, sharp.copy(exposure = exposure).usable)
        }
    }

    @Test
    fun qualityProblemsComeBeforeQuestions() {
        assertEquals(Hint.FIND_LEAVES, Guidance.hint(0))
        assertEquals(Hint.MORE_LIGHT, Guidance.hint(0, sharp.copy(exposure = 0.01f)))
        assertEquals(Hint.REDUCE_GLARE, Guidance.hint(1, sharp.copy(exposure = 0.99f)))
        assertEquals(Hint.CLOSER, Guidance.hint(1, sharp.copy(cropShortSidePx = 159), unsure))
        assertEquals(Hint.HOLD_STILL, Guidance.hint(1, sharp.copy(blurVariance = 49.999), unsure))
        assertEquals(Hint.HOLD_STILL, Guidance.hint(1, sharp.copy(blurVariance = Double.NaN)))
        assertEquals(Hint.KEEP_GOING, Guidance.hint(1, sharp))
    }

    @Test
    fun aBriefHoldOnOneViewDoesNotReplaceFurtherAngleGuidance() {
        val one = unsure.copy(probabilities = mapOf("healthy" to 0.6f, "leaf_spot" to 0.4f))
        assertEquals(Hint.HOLD_LEAF, Guidance.hint(1, sharp, one))
        assertEquals(Hint.KEEP_GOING, Guidance.hint(1, sharp, one, 1_200L))
        assertEquals(Hint.KEEP_GOING, Guidance.hint(1, sharp, one.copy(independentViews = 2)))
        assertEquals(Hint.CLOSER, Guidance.hint(1, sharp.copy(cropShortSidePx = 159), one))
    }

    @Test
    fun questionsDependOnTopTwoClassesAndUnfinishedUncertainty() {
        val scorch = mapOf("nutrient_deficiency" to 0.4f, "leaf_scorch_underwatering" to 0.5f, "pests" to 0.1f)
        val viral = mapOf("healthy" to 0.4f, "viral_disease" to 0.6f)
        assertEquals(Hint.SHOW_UNDERSIDE, Guidance.hint(1, sharp, unsure))
        assertEquals(Hint.SHOW_OLDER_LEAVES, Guidance.hint(1, sharp, unsure.copy(probabilities = scorch)))
        assertEquals(Hint.SHOW_NEWEST_LEAVES, Guidance.hint(1, sharp, unsure.copy(probabilities = viral)))
        assertEquals(Hint.KEEP_GOING, Guidance.hint(1, sharp, unsure.copy(independentViews = 4)))
        assertEquals(Hint.KEEP_GOING, Guidance.hint(1, sharp, unsure.copy(state = LeafState.SEEN)))
    }

    @Test
    fun onlySuspicionAndServerConfirmedDiseaseAreFlags() {
        assertTrue(unsure.flagged)
        assertTrue(LeafVerdict(LeafState.DISEASED, serverConfirmed = true).flagged)
        assertFalse(unsure.copy(state = LeafState.SEEN).flagged)
        assertFalse(unsure.copy(state = LeafState.HEALTHY).flagged)
    }

    @Test
    fun progressCountsSettledLeavesAndFillsOnlyWhenThePassIsCovered() {
        assertEquals(0f, Guidance.progress(0, 0, null, false), 0f)
        assertEquals(0.5f, Guidance.progress(4, 8, null, false), 0.001f)
        assertEquals(0.99f, Guidance.progress(8, 8, null, false), 0.001f)
        assertEquals(1f, Guidance.progress(9, 8, null, true), 0f)
        assertEquals(1f / 3, Guidance.progress(8, 8, 1, false), 0.001f)
        assertEquals(1f, Guidance.progress(8, 8, 3, true), 0f)
    }

    @Test
    fun theVoteAndThePhotoGrowWithSizeUpToTheirOwnLimits() {
        fun side(px: Int) = Quality(px, 200.0, 0.5f)
        assertEquals(side(320).weight, side(448).weight, 0f)
        assertTrue(side(448).photoRank > side(320).photoRank)
        assertEquals(side(448).photoRank, side(900).photoRank, 0f)
        assertEquals(0f, side(159).photoRank, 0f)
    }

    @Test
    fun aHintStaysLongEnoughToReadUnlessTheNextOneIsAboutLight() {
        val pace = HintPace()
        assertEquals(Hint.CLOSER, pace.next(Hint.CLOSER, 0))
        assertEquals(Hint.CLOSER, pace.next(Hint.KEEP_GOING, 899))
        assertEquals(Hint.MORE_LIGHT, pace.next(Hint.MORE_LIGHT, 899))
        assertEquals(Hint.MORE_LIGHT, pace.next(Hint.CLOSER, 1_000))
        assertEquals(Hint.CLOSER, pace.next(Hint.CLOSER, 1_799))
        // A hint that keeps coming back does not restart its own time.
        assertEquals(Hint.CLOSER, pace.next(Hint.CLOSER, 2_600))
        assertEquals(Hint.KEEP_GOING, pace.next(Hint.KEEP_GOING, 2_700))
    }
}
