package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.TopKEntry
import com.plantdiseases.app.util.AquaClassifier
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LeafSensitivityTest {
    private val box = Box(0.25f, 0f, 1f, 0.75f)
    private val width = 240
    private val height = 180
    private val pixels = IntArray(width * height) {
        if ((it / width + it % width) % 2 == 0) 0xff404040.toInt() else 0xffc0c0c0.toInt()
    }

    private fun prediction(score: Float) = AquaClassifier.Prediction(
        CANONICAL_ANALYSIS_CLASS_KEYS.associateWith {
            when (it) {
                "pests" -> score
                "healthy" -> 1f - score
                else -> 0f
            }
        },
        outOfDistribution = false,
    )

    private fun probe(
        active: () -> Boolean = { true },
        classify: (IntArray) -> AquaClassifier.Prediction,
    ) = LeafSensitivity.probe(pixels, width, height, box, "pests", active, classify)

    @Test
    fun onlyAConfirmedDiseaseOnTheMatchingImageAndLeafCanRequestAMap() {
        val region = DetectionRegion(x = 80, y = 0, width = width, height = height)
        val detection = Detection(
            isDiseased = true,
            imageWidth = 320,
            imageHeight = 240,
            primaryRegion = region,
            regions = listOf(region),
        )
        val answer = AnalysisResponse(
            requestedFamily = "gamma",
            verdictStatus = "accepted",
            classKey = "pests",
            diseaseName = "Pests",
            confidence = 1f,
            allProbs = prediction(1f).probabilities,
            topK = listOf(TopKEntry("pests", 1f)),
            detection = detection,
        )
        val healthy = answer.copy(
            classKey = "healthy",
            isHealthy = true,
            allProbs = prediction(0f).probabilities,
            topK = listOf(TopKEntry("healthy", 1f)),
            detection = detection.copy(isDiseased = false),
        )
        assertTrue(LeafSensitivity.eligible(answer, box, 320, 240))
        assertFalse(LeafSensitivity.eligible(healthy, box, 320, 240))
        assertFalse(LeafSensitivity.eligible(answer, box, 240, 320))
        assertFalse(LeafSensitivity.eligible(answer, Box(0f, 0f, 0.2f, 0.2f), 320, 240))
        assertFalse(LeafSensitivity.eligible(answer.copy(abstained = true), box, 320, 240))
        assertFalse(LeafSensitivity.eligible(answer.copy(family = "aqua"), box, 320, 240))
    }

    @Test
    fun qualityChecksRejectTinySoftAndPoorlyLitCrops() {
        assertTrue(LeafSensitivity.usable(pixels, width, height))
        assertFalse(LeafSensitivity.usable(pixels, height * 2, width / 2))
        assertFalse(LeafSensitivity.usable(IntArray(pixels.size) { 0xff808080.toInt() }, width, height))
        val dark = IntArray(pixels.size) { pixels[it] and 0x808080 ushr 3 }
        assertFalse(LeafSensitivity.usable(dark, width, height))
    }

    @Test
    fun twoPassOcclusionMapsBackIntoTheWholeFrameWithoutChangingSourcePixels() {
        val original = pixels.copyOf()
        var calls = 0
        val cells = probe { input ->
            calls++
            val upperRight = 30 * width + 200
            val lowerLeft = 150 * width + 40
            val score = when {
                input[upperRight] != pixels[upperRight] -> 0.35f
                input[lowerLeft] != pixels[lowerLeft] -> 0.65f
                else -> 0.95f
            }
            prediction(score)
        }
        assertEquals(12, calls)
        assertArrayEquals(original, pixels)
        assertEquals(2, cells.size)
        assertEquals(Box(0.75f, 0f, 1f, 0.25f), cells[0].box)
        assertEquals(Box(0.25f, 0.5f, 0.5f, 0.75f), cells[1].box)
        assertEquals(0.60f, cells[0].strength, 0.0001f)
        assertEquals(0.30f, cells[1].strength, 0.0001f)
    }

    @Test
    fun disagreementInvalidProbabilitiesAndOutOfDistributionInputsRejectBeforeProbing() {
        listOf(
            prediction(0.6f),
            prediction(0.01f),
            prediction(Float.NaN),
            prediction(1f).copy(outOfDistribution = true),
            prediction(1f).copy(probabilities = mapOf("pests" to 1f)),
        ).forEach { invalid ->
            var calls = 0
            assertTrue(
                probe {
                    calls++
                    invalid
                }.isEmpty()
            )
            assertEquals(1, calls)
        }
    }

    @Test
    fun weakDiffuseOrMaskSpecificEffectsGiveNoHighlight() {
        assertTrue(probe { if (it === pixels) prediction(0.9f) else prediction(0.85f) }.isEmpty())
        assertTrue(probe { if (it === pixels) prediction(0.9f) else prediction(0.2f) }.isEmpty())
        // A feature confined to the hard edge of the first mask disappears with the inset mask.
        assertTrue(probe { prediction(if (it.first() == pixels.first()) 0.9f else 0.1f) }.isEmpty())
    }

    @Test
    fun cancellationOrRejectedMaskDiscardsAnyPartialMap() {
        var calls = 0
        val cancelled = probe(active = { calls < 4 }) {
            calls++
            prediction(0.9f)
        }
        assertEquals(4, calls)
        assertTrue(cancelled.isEmpty())
        calls = 0
        val rejected = probe {
            calls++
            prediction(0.9f).copy(outOfDistribution = calls == 5)
        }
        assertEquals(5, calls)
        assertTrue(rejected.isEmpty())
    }
}
