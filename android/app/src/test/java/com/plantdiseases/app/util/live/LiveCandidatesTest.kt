package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.TopKEntry
import kotlin.random.Random
import org.junit.Assert.assertArrayEquals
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
class LiveCandidatesTest {
    private val selector = LiveCandidates(Random(98))
    private val box = Box(0.1f, 0.1f, 0.9f, 0.9f)
    private val jpeg = byteArrayOf(1, 2, 3)

    private fun EvidenceLedger.add(time: Long, size: Int, pests: Float, hash: Long) {
        observe(
            time,
            mapOf("healthy" to 1f - pests, "pests" to pests),
            Quality(size, 200.0, 0.5f),
            abstained = false,
            embeddingHash = hash,
        )
    }

    private fun unsure(risk: Float = 0.90f, time: Long = 1L) = EvidenceLedger().apply {
        add(time, 240, risk, 0L)
    }

    private fun healthy(time: Long = 1L) = EvidenceLedger().apply {
        add(time, 320, 0.01f, 0L)
        add(time + 1, 240, 0.01f, -1L)
    }

    private val region = DetectionRegion(x = 80, y = 60, width = 640, height = 480)
    private fun response() = AnalysisResponse(
        requestedFamily = "gamma",
        verdictStatus = "accepted",
        classKey = "pests",
        diseaseName = "Pests",
        confidence = 1f,
        allProbs = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "pests") 1f else 0f },
        topK = listOf(TopKEntry("pests", 1f)),
        detection = Detection(
            isDiseased = true,
            imageWidth = 800,
            imageHeight = 600,
            primaryRegion = region,
            regions = listOf(region),
        ),
    )

    @Test
    fun concerningTracksComeFirstWithAtMostTwoHealthyAuditsAndEightTotal() {
        for (id in 100..150) selector.offer(id, healthy(id.toLong()), id.toLong(), box, jpeg)
        val audits = selector.select()
        assertEquals(2, audits.size)
        assertTrue(audits.all { it.audit })
        assertEquals(audits.map { it.id }, selector.select().map { it.id })

        for (id in 1..7) selector.offer(id, unsure(id / 10f + 0.2f, id.toLong()), id.toLong(), box, jpeg)
        val mixed = selector.select()
        assertEquals(8, mixed.size)
        assertEquals(1, mixed.count { it.audit })
        assertEquals(listOf(7, 6, 5, 4, 3, 2, 1), mixed.take(7).map { it.id })
        selector.offer(8, unsure(1f, 8L), 8L, box, jpeg)
        selector.offer(9, unsure(0.95f, 9L), 9L, box, jpeg)
        assertEquals(listOf(8, 9, 7, 6, 5, 4, 3, 2), selector.select().map { it.id })
    }

    @Test
    fun selectedSeenAndHealthyLeavesSurviveTrimmingAndWinSharedFrames() {
        for (id in 1..10) selector.offer(id, unsure(1f, id.toLong()), id.toLong(), box, jpeg)
        val seen = EvidenceLedger().apply { add(1L, 300, 0.01f, 0L) }
        selector.offer(20, seen, 1L, box, jpeg, selected = true)
        selector.offer(21, healthy(21L), 21L, box, jpeg, selected = true)
        for (id in 22..30) selector.offer(id, unsure(1f, id.toLong()), id.toLong(), box, jpeg)
        val frames = selector.select()
        assertEquals(listOf(20, 21), frames.take(2).map { it.id })
        assertEquals(8, frames.size)
        assertEquals(8, frames.distinctBy { it.timestampMs }.size)
        assertFalse(frames.first().audit)
        assertTrue(frames[1].audit)
    }

    @Test
    fun sharedFramesCannotCrowdOutDistinctFlagsOrSpareAudits() {
        for (id in 1..8) {
            val time = (id + 1L) / 2
            selector.offer(id, unsure(1f, time), time, box, jpeg, selected = id % 2 == 1)
        }
        selector.offer(9, unsure(0.6f, 5L), 5L, box, jpeg)
        selector.offer(10, healthy(1L), 1L, box, jpeg, selected = true)
        selector.offer(11, healthy(6L), 6L, box, jpeg)
        selector.offer(12, healthy(7L), 7L, box, jpeg)
        val frames = selector.select()
        assertEquals(7, frames.size)
        assertEquals(setOf(1L, 2L, 3L, 4L, 5L, 6L, 7L), frames.map { it.timestampMs }.toSet())
        assertEquals(2, frames.count { it.audit })
    }

    @Test
    fun anEvictedPhotoCannotBlockAUsableReplacement() {
        val ledger = unsure(0.6f, 0L)
        selector.offer(1, ledger, 0L, box, jpeg)
        for (id in 2..9) selector.offer(id, unsure(1f, id.toLong()), id.toLong(), box, jpeg)
        assertNull(ledger.verdict.bestTimestampMs)
        ledger.add(11L, 180, 0.6f, 0L)
        selector.offer(1, ledger, 11L, box, byteArrayOf(7), selected = true)
        assertEquals(11L, selector.select().first().timestampMs)
        assertArrayEquals(byteArrayOf(7), selector.select().first().jpeg)
    }

    @Test
    fun spreadSamplesLeadWithinEachGroup() {
        for (id in 1..4) {
            selector.offer(id, unsure(1f - id * 0.05f, id.toLong()), id.toLong(), box, jpeg)
        }
        selector.markSample(2, SampleRegion(0, null))
        selector.markSample(3, SampleRegion(0, null))
        selector.markSample(4, SampleRegion(2, null))
        val frames = selector.select()
        assertEquals(listOf(2, 4, 3, 1), frames.map { it.id })
    }

    @Test
    fun seenLeafBecomesAnAuditOnlyAfterASecondViewEvenWhenItsBestPhotoDidNotChange() {
        val ledger = EvidenceLedger().apply { add(1L, 320, 0.01f, 0L) }
        selector.offer(1, ledger, 1L, box, jpeg)
        assertTrue(selector.select().isEmpty())
        ledger.add(2L, 240, 0.01f, -1L)
        val audit = selector.select().single()
        assertTrue(audit.audit)
        assertEquals(1L, audit.timestampMs)
        assertTrue(audit.apply(response()))
        assertEquals(LeafState.DISEASED, ledger.verdict.state)
        assertFalse(audit.apply(response()))
        assertTrue(selector.select().isEmpty())
    }

    @Test
    fun changedLocalVerdictRejectsStaleAuditAndUpdatesPriority() {
        val ledger = healthy()
        selector.offer(1, ledger, 1L, box, jpeg)
        val old = selector.select().single()
        ledger.add(3L, 180, 0.95f, 0xffffL)
        assertFalse(old.apply(response()))
        val current = selector.select().single()
        assertFalse(current.audit)
        assertFalse(current.apply(response().copy(abstained = true)))
        assertTrue(current.apply(response()))
    }

    @Test
    fun newerFrameReplacesOldOneAndClearingRejectsRepliesFromPreviousPass() {
        val ledger = unsure()
        selector.offer(1, ledger, 1L, box, jpeg)
        val old = selector.select().single()
        ledger.add(2L, 320, 0.99f, -1L)
        assertTrue(selector.select().isEmpty())
        selector.offer(1, ledger, 2L, box, byteArrayOf(4))
        selector.offer(1, ledger, 1L, box, jpeg)
        val newer = selector.select().single()
        assertArrayEquals(byteArrayOf(4), newer.jpeg)
        assertFalse(old.apply(response()))
        selector.clear()
        selector.offer(1, unsure(), 1L, box, jpeg)
        assertFalse(newer.apply(response()))
        assertFalse(ledger.verdict.serverConfirmed)
    }

    @Test
    fun rejectsInvalidOrOversizedFramesAndKeepsBytesImmutable() {
        val ledger = unsure()
        selector.offer(1, ledger, 1L, box, byteArrayOf())
        selector.offer(1, ledger, 1L, box, ByteArray(1024 * 1024 + 1))
        selector.offer(1, ledger, 1L, box.copy(top = -1f), jpeg)
        selector.offer(1, ledger, 2L, box, jpeg)
        assertTrue(selector.select().isEmpty())
        selector.offer(1, ledger, 1L, box, jpeg)
        jpeg.fill(0)
        val upload = selector.select().single()
        upload.jpeg.fill(0)
        assertArrayEquals(byteArrayOf(1, 2, 3), upload.jpeg)
    }
}
