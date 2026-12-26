package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.TopKEntry
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Two synthetic observations in a padded detector frame. No model or camera needed. */
class LivePipelineTest {
    private val tracker = LeafTracker()
    private val ledgers = mutableMapOf<Int, EvidenceLedger>()
    private val transform = DetectorMath.letterbox(800, 400, 320)
    private val healthy = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "healthy") 1f else 0f }

    private fun observe(time: Long, closer: Boolean): List<LeafTrack> {
        val x = if (closer) 0.0625f else 0.125f
        val left = transform.restore(floatArrayOf(x, 0.3125f, 0.5f - x, 0.6875f))
        val right = transform.restore(floatArrayOf(x + 0.5f, 0.3125f, 1f - x, 0.6875f))
        val detections = DetectorMath.nms(
            listOf(
                LeafDetection(left, if (closer) 0.8f else 1f),
                LeafDetection(left, 0.7f),
                LeafDetection(right, 0.9f),
            ),
            0.5f,
            8,
        )
        return tracker.update(detections, time).onEach { leaf ->
            val quality = Quality((leaf.box.width * 800).toInt(), 200.0, 0.5f)
            ledgers.getOrPut(leaf.id) { EvidenceLedger() }.observe(
                time,
                healthy,
                quality,
                abstained = false,
                embeddingHash = if (closer) -1L else 0L,
            )
        }
    }

    @Test
    fun changingRankCannotSwapTheLeafConfirmedByGammaOrOverwriteItsLocalVote() {
        val first = observe(100L, false)
        val second = observe(200L, true)
        assertEquals(2, second.size)
        val left = second.single { it.box.left < 0.5f }
        assertEquals(first.single { it.box.left < 0.5f }.id, left.id)
        val right = second.single { it.id != left.id }
        val ledger = ledgers.getValue(left.id)
        val local = ledger.verdict
        assertEquals(LeafState.HEALTHY, local.state)
        assertEquals(2, local.independentViews)
        val region = DetectionRegion(x = 50, y = 50, width = 300, height = 300)
        val reply = AnalysisResponse(
            requestedFamily = "gamma",
            verdictStatus = "accepted",
            classKey = "pests",
            diseaseName = "Pests",
            confidence = 1f,
            allProbs = healthy.keys.associateWith { if (it == "pests") 1f else 0f },
            topK = listOf(TopKEntry("pests", 1f)),
            detection = Detection(
                isDiseased = true,
                imageWidth = 800,
                imageHeight = 400,
                primaryRegion = region,
                regions = listOf(region),
            ),
        )
        assertFalse(ledger.applyConfirmation(reply, 100L, left.box))
        assertFalse(ledgers.getValue(right.id).applyConfirmation(reply, 200L, right.box))
        assertTrue(ledger.applyConfirmation(reply, 200L, left.box))
        assertEquals(LeafState.DISEASED, ledger.verdict.state)
        assertEquals(LeafState.HEALTHY, ledgers.getValue(right.id).verdict.state)
        val report = LiveTrackReport(left.id, local.independentViews, local.probabilities, local.state, reply.classKey, true)
        val exported = Json.decodeFromString<LiveTrackReport>(Json.encodeToString(report))
        assertEquals(healthy, exported.probabilities)
        assertEquals(LeafState.HEALTHY, exported.state)
        assertEquals("pests", exported.confirmedClass)
    }
}
