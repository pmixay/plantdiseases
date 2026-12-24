package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveCandidatesTest {
    private val selector = LiveCandidates()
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

    private fun healthy(time: Long = 1L, risk: Float = 0.01f) = EvidenceLedger().apply {
        add(time, 320, risk, 0L)
        add(time + 1, 240, risk, -1L)
    }

    /** One view that looks healthy. The phone cannot settle it yet. */
    private fun seen(risk: Float = 0.01f) = EvidenceLedger().apply { add(1L, 300, risk, 0L) }

    private fun selected() = selector.select().map { it.id }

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
    fun aGreenPlantFillsAllEightSlotsWithItsRiskiestLeaves() {
        for (id in 1..10) selector.offer(id, healthy(5L, id / 200f), 5L, box, jpeg)
        val frames = selector.select()
        assertEquals((10 downTo 3).toList(), frames.map { it.id })
        assertTrue(frames.all { it.primary && it.audit })
        assertEquals(10, selector.size)
        // A leaf that comes later has the same chance.
        selector.offer(11, healthy(5L, 0.09f), 5L, box, jpeg)
        assertEquals(listOf(11, 10, 9, 8, 7, 6, 5, 4), selected())
        assertEquals(10, selector.size)
    }

    @Test
    fun suspiciousThenUnclearLeavesLeaveOnlyTheRestToHealthyOnes() {
        for (id in 1..10) selector.offer(id, healthy(5L, id / 200f), 5L, box, jpeg)
        selector.offer(20, seen(0.02f), 1L, box, jpeg)
        selector.offer(21, seen(0.03f), 1L, box, jpeg)
        selector.offer(30, unsure(0.3f), 1L, box, jpeg)
        selector.offer(31, unsure(0.9f), 1L, box, jpeg)
        val mixed = selector.select()
        assertEquals(listOf(31, 30, 21, 20, 10, 9, 8, 7), mixed.map { it.id })
        assertEquals(listOf(10, 9, 8, 7), mixed.filter { it.audit }.map { it.id })
        for (id in 32..38) selector.offer(id, unsure(id / 100f), 1L, box, jpeg)
        assertEquals(listOf(31, 38, 37, 36, 35, 34, 33, 32), selected())
    }

    @Test
    fun aTappedLeafLeadsItsGroupAndSurvivesTrimming() {
        for (id in 1..10) selector.offer(id, healthy(5L, id / 200f), 5L, box, jpeg)
        selector.offer(11, healthy(5L, 0.001f), 5L, box, jpeg, selected = true)
        assertEquals(listOf(11, 10, 9, 8, 7, 6, 5, 4), selected())
        for (id in 20..22) selector.offer(id, seen(id / 1000f), 1L, box, jpeg, selected = id == 20)
        assertEquals(listOf(20, 22, 21, 11, 10, 9, 8, 7), selected())
        for (id in 30..32) selector.offer(id, unsure(id / 100f), 1L, box, jpeg, selected = id == 30)
        assertEquals(listOf(30, 32, 31, 20, 22, 21, 11, 10), selected())
    }

    /** A leaf with a photo from a second side, taken 1 ms after the first one. */
    private fun offerBothSides(id: Int, risk: Float, selected: Boolean = false) = EvidenceLedger().also { ledger ->
        ledger.add(1L, 320, risk, 0L)
        selector.offer(id, ledger, 1L, box, byteArrayOf(id.toByte()), selected)
        ledger.add(2L, 240, risk, -1L)
        selector.offer(id, ledger, 2L, box.copy(left = 0.2f), byteArrayOf((10 * id).toByte()))
    }

    @Test
    fun aSecondViewFillsAFreePlaceAndNeverConfirmsTheLeaf() {
        val ledger = offerBothSides(1, 0.9f)
        selector.markBand(1, 2)
        selector.offer(2, unsure(0.95f), 1L, box, jpeg)
        val frames = selector.select()
        assertEquals(listOf(2 to 0, 1 to 0, 1 to 1), frames.map { it.id to it.view })
        assertEquals(listOf(null, 2, 2), frames.map { it.band })
        val second = frames.last()
        assertFalse(second.primary)
        assertEquals(2L, second.timestampMs)
        assertEquals(box.copy(left = 0.2f), second.box)
        assertArrayEquals(byteArrayOf(10), second.jpeg)
        assertFalse(second.apply(response()))
        assertFalse(ledger.verdict.serverConfirmed)
        assertTrue(frames[1].apply(response()))
        assertTrue(ledger.verdict.serverConfirmed)
    }

    @Test
    fun spareSlotsGoToSecondViewsOfSuspiciousLeavesThenOfTappedOnes() {
        offerBothSides(1, 0.01f)
        offerBothSides(2, 0.01f, selected = true)
        offerBothSides(3, 0.9f)
        for (id in 4..5) selector.offer(id, healthy(5L), 5L, box, jpeg)
        fun seconds() = selector.select().filterNot { it.primary }.map { it.id }
        assertEquals(listOf(3, 2, 1), seconds())
        selector.offer(6, healthy(5L), 5L, box, jpeg)
        assertEquals(listOf(3, 2), seconds())
        selector.offer(7, healthy(5L), 5L, box, jpeg)
        assertEquals(listOf(3), seconds())
        selector.offer(8, healthy(5L), 5L, box, jpeg)
        assertEquals(8, selector.select().size)
        assertTrue(seconds().isEmpty())
        // Every healthy leaf goes before any second view.
        selector.offer(9, healthy(5L), 5L, box, jpeg)
        assertEquals(8, selector.select().count { it.primary })
    }

    @Test
    fun anEvictedPhotoCannotBlockAUsableReplacement() {
        val ledger = unsure(0.6f, 0L)
        selector.offer(1, ledger, 0L, box, jpeg)
        for (id in 2..11) selector.offer(id, unsure(1f, id.toLong()), id.toLong(), box, jpeg)
        assertNull(ledger.verdict.bestTimestampMs)
        ledger.add(12L, 180, 0.6f, 0L)
        selector.offer(1, ledger, 12L, box, byteArrayOf(7), selected = true)
        assertEquals(12L, selector.select().first().timestampMs)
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
        assertEquals(listOf(2, 4, 3, 1), selected())
        for (id in 11..14) selector.offer(id, healthy(5L, (20 - id) / 200f), 5L, box, jpeg)
        selector.markSample(12, SampleRegion(0, null))
        selector.markSample(13, SampleRegion(0, null))
        selector.markSample(14, SampleRegion(2, null))
        assertEquals(listOf(2, 4, 3, 1, 12, 14, 13, 11), selected())
    }

    @Test
    fun seenLeafBecomesAnAuditOnlyAfterASecondViewEvenWhenItsBestPhotoDidNotChange() {
        val ledger = EvidenceLedger().apply { add(1L, 320, 0.01f, 0L) }
        selector.offer(1, ledger, 1L, box, jpeg)
        assertFalse(selector.select().single().audit)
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
        val (newer, second) = selector.select()
        assertEquals(listOf(2L, 1L), listOf(newer.timestampMs, second.timestampMs))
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
