package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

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
    fun onlyFinishedLeavesWithSufficientCoverageEndAScan() {
        val complete = listOf(unsure.copy(independentViews = 4), LeafVerdict(LeafState.HEALTHY, 2))
        assertFalse(Guidance.shouldStop(emptyList()))
        assertFalse(Guidance.shouldStop(complete + unsure))
        assertTrue(Guidance.shouldStop(complete))
        assertFalse(Guidance.shouldStop(complete, 0.69f))
        assertTrue(Guidance.shouldStop(complete, 0.70f))
        assertFalse(Guidance.shouldStop(emptyList(), 1f))
    }

    @Test
    fun progressCountsFinishedLeavesAndCapsArAtMinimumCoverage() {
        assertEquals(0f, Guidance.progressFraction(0, 0), 0.001f)
        assertEquals(0.5f, Guidance.progressFraction(1, 2), 0.001f)
        assertEquals(0.5f, Guidance.progressFraction(2, 2, 0.35f), 0.001f)
        assertEquals(1f, Guidance.progressFraction(2, 2, 0.70f), 0.001f)
        assertEquals(1f, Guidance.progressFraction(8, 2, 1f), 0.001f)
    }
}
