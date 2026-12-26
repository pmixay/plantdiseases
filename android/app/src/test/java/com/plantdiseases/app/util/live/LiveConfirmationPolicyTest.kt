package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.PredictionSet
import com.plantdiseases.app.data.model.TopKEntry
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveConfirmationPolicyTest {
    private val box = Box(0.1f, 0.1f, 0.9f, 0.9f)

    /** Fills less than 0.6 of the picture, so other leaves may share it. */
    private val wide = Box(0.1f, 0.1f, 0.8f, 0.8f)
    private val region = DetectionRegion(x = 80, y = 60, width = 640, height = 480)

    private fun ledger() = EvidenceLedger().apply {
        observe(123L, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
    }

    private fun result(key: String = "pests") = AnalysisResponse(
        requestedFamily = "gamma",
        verdictStatus = "accepted",
        classKey = key,
        diseaseName = key,
        confidence = 1f,
        isHealthy = key == "healthy",
        allProbs = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == key) 1f else 0f },
        topK = listOf(TopKEntry(key, 1f)),
        predictionSet = PredictionSet(classes = listOf(key)),
        detection = Detection(
            isDiseased = key != "healthy",
            imageWidth = 800,
            imageHeight = 600,
            primaryRegion = region,
            regions = listOf(region),
        ),
    )

    @Test
    fun confirmationRoundTripsAndConfirmsOnlyOnce() {
        val batch = LiveConfirmation(true, listOf(result(), result("healthy")))
        val decoded = Json.decodeFromString<LiveConfirmation>(Json.encodeToString(batch))
        val track = ledger()
        val local = track.verdict.probabilities
        assertTrue(track.applyConfirmation(decoded.results.first(), 123L, box))
        assertEquals(LeafState.DISEASED, track.verdict.state)
        assertTrue(track.verdict.serverConfirmed)
        assertEquals(local, track.verdict.probabilities)
        assertFalse(track.applyConfirmation(decoded.results.last(), 123L, box))
        assertEquals(LeafState.DISEASED, track.verdict.state)
        val healthy = ledger()
        assertTrue(healthy.applyConfirmation(decoded.results.last(), 123L, box))
        assertEquals(LeafState.HEALTHY, healthy.verdict.state)
        assertEquals(LiveConfirmation(false), Json.decodeFromString<LiveConfirmation>("""{"available":false}"""))
    }

    @Test
    fun unsafeDiagnosisNeverConfirms() {
        val ok = result()
        val track = ledger()
        listOf(
            ok.copy(available = false),
            ok.copy(abstained = true),
            ok.copy(abstentionReason = "ood"),
            ok.copy(verdictStatus = null),
            ok.copy(verdictStatus = "abstained"),
            ok.copy(warnings = listOf("blurry_image")),
            ok.copy(warnings = listOf("low_confidence")),
            ok.copy(predictionSet = PredictionSet(classes = listOf("pests", "leaf_spot"))),
            ok.copy(predictionSet = PredictionSet(classes = listOf("healthy"))),
            ok.copy(classKey = "unknown"),
            ok.copy(allProbs = emptyMap()),
            ok.copy(isHealthy = true),
            ok.copy(confidence = 0.1f),
            ok.copy(family = "aqua"),
            ok.copy(family = "frontier"),
            ok.copy(requestedFamily = "frontier"),
            ok.copy(familyFallbackReason = "unavailable"),
            ok.copy(detection = ok.detection?.copy(isDiseased = false)),
            result("not_a_plant"),
        ).forEach { assertFalse(track.applyConfirmation(it, 123L, box)) }
        assertFalse(track.verdict.serverConfirmed)
        assertEquals(LeafState.UNSURE, track.verdict.state)
    }

    @Test
    fun frontierAnswerConfirmsUnderTheSameRulesAsGamma() {
        val second = result().copy(family = "frontier", requestedFamily = "frontier")
        val track = ledger()
        assertFalse(track.applyConfirmation(second.copy(warnings = listOf("low_confidence")), 123L, box))
        assertFalse(track.applyConfirmation(second.copy(confidence = 0.7f), 123L, box))
        assertFalse(track.applyConfirmation(second.copy(abstained = true), 123L, box))
        assertTrue(track.applyConfirmation(second, 123L, box))
        assertEquals(LeafState.DISEASED, track.verdict.state)
        val decoded = Json.decodeFromString<LiveConfirmation>(
            """{"available":false,"frontier":{"status":"unavailable","requested":1,"frames":[]}}""",
        )
        assertEquals("unavailable", decoded.frontier?.status)
    }

    @Test
    fun aLeafPhotoIsAboutItsTargetDespiteNeighbourEdges() {
        val ok = result()
        val detection = requireNotNull(ok.detection)
        val edge = DetectionRegion(x = 0, y = 0, width = 90, height = 600)
        assertTrue(ledger().applyConfirmation(ok.copy(detection = detection.copy(regions = listOf(region, edge))), 123L, box))
        val none = detection.copy(primaryRegion = null, regions = emptyList())
        assertTrue(ledger().applyConfirmation(ok.copy(detection = none), 123L, box))
        assertFalse(ledger().applyConfirmation(ok.copy(detection = none), 123L, wide))
        val neighbour = detection.copy(primaryRegion = edge, regions = listOf(region, edge))
        assertFalse(ledger().applyConfirmation(ok.copy(detection = neighbour), 123L, box))
    }

    @Test
    fun aWeakOrAmbiguousAnswerDescribesTheLeafWithoutConfirmingIt() {
        val ok = result()
        val weak = listOf(
            ok.copy(warnings = listOf("low_confidence")),
            ok.copy(predictionSet = PredictionSet(classes = listOf("pests", "leaf_spot"))),
            ok.copy(detection = ok.detection?.copy(isDiseased = false)),
        )
        for (answer in weak) {
            assertTrue(answer.describesLeaf(box))
            assertFalse(answer.canConfirmLeaf(box))
        }
        assertFalse(ok.copy(abstained = true).describesLeaf(box))
        assertFalse(ok.copy(warnings = listOf("blurry_image")).describesLeaf(box))
        assertFalse(ok.describesLeaf(Box(0f, 0f, 0.4f, 0.4f)))
    }

    @Test
    fun aWideFrameWithSeveralOrInconsistentRegionsCannotConfirm() {
        val track = ledger()
        val ok = result()
        val detection = requireNotNull(ok.detection)
        val other = region.copy(x = 0, y = 0, width = 64, height = 48)
        listOf(emptyList(), listOf(other), listOf(region, other)).forEach { regions ->
            val response = ok.copy(detection = detection.copy(regions = regions))
            assertFalse(track.applyConfirmation(response, 123L, wide))
        }
        assertFalse(track.verdict.serverConfirmed)
        assertTrue(track.applyConfirmation(ok, 123L, wide))
    }

    @Test
    fun staleFrameOrMismatchedLeafNeverConfirms() {
        val track = ledger()
        val ok = result()
        val detection = requireNotNull(ok.detection)
        assertFalse(track.applyConfirmation(ok, 122L, box))
        assertFalse(track.applyConfirmation(ok, 123L, Box(0f, 0f, 0.4f, 0.4f)))
        assertFalse(track.applyConfirmation(ok, 123L, Box(-0.1f, 0f, 1f, 1f)))
        listOf(
            null,
            detection.copy(primaryRegion = null),
            detection.copy(imageWidth = 0),
            detection.copy(primaryRegion = region.copy(x = -1)),
            detection.copy(primaryRegion = region.copy(width = Int.MAX_VALUE)),
            detection.copy(primaryRegion = region.copy(width = 40)),
        ).forEach { assertFalse(track.applyConfirmation(ok.copy(detection = it), 123L, box)) }
        assertFalse(track.verdict.serverConfirmed)
    }
}
