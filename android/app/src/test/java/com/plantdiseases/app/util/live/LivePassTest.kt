package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveFrontier
import com.plantdiseases.app.data.model.LiveFrontierFrame
import com.plantdiseases.app.data.model.TopKEntry
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LivePassTest {
    private val metrics = LiveSessionReport("test", 500L, 3, 5.0, 0, inputSize = 320, modelVersion = "fixture")
    private val pass = LivePass()
    private val quality = Quality(240, 200.0, 0.5f)
    private val tracks = listOf(
        LeafDetection(Box(0f, 0f, 0.5f, 1f), 1f),
        LeafDetection(Box(0.5f, 0f, 1f, 1f), 1f),
    )
    private val pests = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "pests") 1f else 0f }
    private val healthy = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "healthy") 1f else 0f }
    private val suspected = LeafObservation(quality, pests, false, 0L)
    private val region = DetectionRegion(x = 0, y = 0, width = 400, height = 600)
    private val answer = AnalysisResponse(
        requestedFamily = "gamma",
        verdictStatus = "accepted",
        classKey = "pests",
        diseaseName = "Pests",
        confidence = 1f,
        allProbs = pests,
        topK = listOf(TopKEntry("pests", 1f)),
        detection = Detection(
            isDiseased = true,
            imageWidth = 800,
            imageHeight = 600,
            primaryRegion = region,
            regions = listOf(region),
        ),
    )
    private val response = LiveConfirmation(true, listOf(answer))

    @Test
    fun frameEncodesOnceAndOnlyTheOverlappingLeafIsConfirmedAfterExplicitRequest() {
        var encoded = 0
        val frame = pass.observe(tracks, 1L, { suspected }) { byteArrayOf((++encoded).toByte()) }
        assertEquals(1, encoded)
        assertFalse(frame.ready)
        assertEquals(Hint.SHOW_UNDERSIDE, frame.hint)
        assertTrue(frame.leaves.all { it.state == LeafState.UNSURE })
        val result = pass.finish(metrics)
        assertFalse(result.merge(response))
        assertEquals(1, result.begin().size)
        assertTrue(result.begin().isEmpty())
        assertTrue(result.merge(response))
        assertFalse(result.merge(response))
        assertEquals(answer, result.answer(1))
        assertNull(result.answer(2))
        assertTrue(result.report.completed)
        assertEquals(2, result.report.totalTracks)
        assertEquals(listOf("pests", null), result.report.tracks.map { it.confirmedClass })
        assertTrue(result.report.tracks.all { it.state == LeafState.UNSURE && it.probabilities == pests })
    }

    @Test
    fun missingModelAbstentionAndBadQualityNeverEncodeOrVote() {
        val unusable = listOf(
            LeafObservation(quality),
            suspected.copy(abstained = true),
            suspected.copy(quality = quality.copy(cropShortSidePx = 100)),
            suspected.copy(quality = quality.copy(blurVariance = 3.0)),
            suspected.copy(quality = quality.copy(exposure = 1f)),
        )
        unusable.forEachIndexed { index, observation ->
            val frame = pass.observe(tracks, index.toLong(), { observation }) { error("must stay image-free") }
            assertTrue(frame.leaves.all { it.state == LeafState.SCANNING })
        }
        val review = pass.finish(metrics)
        assertTrue(review.frames.isEmpty())
        assertTrue(review.begin().isEmpty())
        assertTrue(review.report.tracks.all { it.views == 0 })
    }

    @Test
    fun flagsKeepBothSlotsAndOccludedLeavesAreAbsentButAuditable() {
        val detections = (0..5).map { LeafDetection(Box(it / 6f, 0f, (it + 1) / 6f, 1f), 1f) }
        val ids = mutableListOf<Int>()
        repeat(3) { time ->
            pass.observe(detections, time.toLong(), {
                ids += it.id
                suspected
            }) { byteArrayOf(1) }
        }
        assertEquals(6, ids.size)
        assertEquals(2, ids.distinct().size)
        assertTrue(ids.distinct().size <= 2)
        assertTrue(pass.observe(emptyList(), 1200L, { error("no leaves") }) { null }.leaves.isEmpty())
        val result = pass.finish(metrics)
        assertEquals(6, result.report.tracks.size)
        assertTrue(result.frames.size <= 2)
    }

    @Test
    fun healthyAuditPreservesTheLocalDecisionAndItsBestFrameAcrossDisagreement() {
        val leaf = listOf(tracks.first())
        val observation = suspected.copy(probabilities = healthy, quality = quality.copy(cropShortSidePx = 320))
        pass.observe(leaf, 100L, { observation }) { byteArrayOf(23) }
        val frame = pass.observe(leaf, 200L, { observation.copy(quality = quality, appearance = -1L) }) {
            error("best frame retained")
        }
        assertTrue(frame.ready)
        val result = pass.finish(metrics)
        assertArrayEquals(byteArrayOf(23), result.begin().single().jpeg)
        assertTrue(result.merge(LiveConfirmation(true, listOf(answer))))
        val report = result.report.tracks.single()
        assertTrue(report.audit)
        assertEquals(LeafState.HEALTHY, report.state)
        assertEquals(healthy, report.probabilities)
        assertEquals("pests", report.confirmedClass)
    }

    @Test
    fun lateAndPartialRepliesCannotUpdateAnyTrack() {
        val outcomes = listOf(null, LiveConfirmation(false), LiveConfirmation(true, emptyList()), LiveConfirmation(true, listOf(answer, answer)), response)
        for (outcome in outcomes) {
            val scan = LivePass()
            scan.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
            val result = scan.finish(metrics)
            result.begin()
            if (outcome === response) result.clear()
            assertFalse(result.merge(outcome))
            assertTrue(result.report.tracks.all { it.confirmedClass == null })
            assertTrue(result.begin().isEmpty())
        }
    }

    @Test
    fun singleLeafFrameIsPreferredForGammaEvenWithSlightlyLowerQuality() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        pass.observe(tracks.take(1), 2L, { suspected.copy(quality = quality.copy(cropShortSidePx = 200)) }) { byteArrayOf(2) }
        val review = pass.finish(metrics)
        assertArrayEquals(byteArrayOf(2), review.frames.single { it.id == 1 }.jpeg)
        assertArrayEquals(byteArrayOf(1), review.frames.single { it.id == 2 }.jpeg)
        assertEquals(1, review.report.tracks.first().views)
    }

    @Test
    fun plantOverviewTravelsWithThePassAndCanBeClaimedOnlyOnce() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val wide = listOf(
            LeafDetection(Box(0.1f, 0.1f, 0.35f, 0.4f), 1f),
            LeafDetection(Box(0.55f, 0.55f, 0.85f, 0.9f), 1f),
        )
        pass.observe(wide, 2_000L, { suspected }) { byteArrayOf(2) }
        val result = pass.finish(metrics)
        assertTrue(result.hasOverview)
        assertArrayEquals(byteArrayOf(2), result.takePlant())
        assertNull(result.takePlant())
        assertFalse(result.hasOverview)
        assertFalse(result.requested)
        assertTrue(result.begin().isNotEmpty())
    }

    @Test
    fun eachPassHasOneOperationIdSharedByBothUploads() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val first = pass.finish(metrics)
        val other = LivePass().also { it.observe(tracks, 1L, { suspected }) { byteArrayOf(1) } }.finish(metrics)
        assertEquals(first.passId, UUID.fromString(first.passId).toString())
        assertFalse(first.passId == other.passId)
        // Claiming the uploads does not change the id they are sent under.
        val id = first.passId
        first.begin()
        first.takePlant()
        assertEquals(id, first.passId)
    }

    @Test
    fun pendingCountsLeavesThatStillNeedAViewAndCoverageIsRecorded() {
        val frame = pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        assertFalse(frame.ready)
        assertEquals(2, frame.pending)
        val result = pass.finish(metrics)
        assertFalse(result.report.covered)
        result.markCovered()
        assertTrue(result.report.covered)
    }

    @Test
    fun frontierAnswersConfirmAndAreMarkedInTheReport() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val result = pass.finish(metrics)
        assertTrue(result.begin().isNotEmpty())
        assertTrue(result.awaiting)
        val second = answer.copy(family = "frontier", requestedFamily = "frontier")
        val reply = LiveConfirmation(
            true,
            listOf(second),
            LiveFrontier("ran", 1, listOf(LiveFrontierFrame(0, "pests", 0.5f, "accepted"))),
        )
        assertTrue(result.merge(reply))
        assertFalse(result.awaiting)
        assertEquals(second, result.answer(1))
        assertEquals("ran", result.report.frontierStatus)
        assertTrue(result.report.tracks.single { it.id == 1 }.frontier)
        assertFalse(result.report.tracks.single { it.id == 2 }.frontier)
    }

    @Test
    fun clearingReviewDropsBothUploads() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val result = pass.finish(metrics)
        assertTrue(result.hasOverview)
        result.clear()
        assertFalse(result.hasOverview)
        assertNull(result.takePlant())
        assertTrue(result.begin().isEmpty())
    }

    @Test
    fun tiledAppearanceUsesNeighbourContrastAcrossResolutions() {
        fun hash(scale: Int, reverse: Boolean): Long {
            val w = 9 * scale
            val h = 8 * scale
            val pixels = IntArray(w * h) {
                val x = it % w / scale
                (if (reverse) 8 - x else x) * 0x101010
            }
            return LiveFrameAnalyzer.differenceHash(pixels, w, h)
        }
        assertEquals(0L, hash(3, false))
        assertEquals(-1L, hash(3, true))
        assertEquals(hash(3, true), hash(5, true))
    }
}
