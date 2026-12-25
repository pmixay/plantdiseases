package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.LiveViews
import com.plantdiseases.app.data.model.TopKEntry
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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

    private fun offer(id: Int, ledger: EvidenceLedger, time: Long = 1L, selected: Boolean = false) =
        selector.offer(id, ledger, time, box, jpeg, selected)

    @Test
    fun aLeafKeepsItsThirdOfThePlant() {
        offer(1, unsure())
        offer(2, healthy())
        assertTrue(selector.select().all { it.band == null })
        selector.place(mapOf(1 to 2, 7 to 0))
        assertEquals(mapOf(1 to 2, 2 to null), selector.select().associate { it.id to it.band })
        selector.clear()
        offer(1, unsure())
        assertEquals(null, selector.select().single().band)
    }

    @Test
    fun tappedLeavesLeadThenSuspiciousOnesThenTheRest() {
        val unclear = EvidenceLedger().apply { observeUnclear(1L, Quality(320, 200.0, 0.5f)) }
        assertTrue(offer(1, unclear))
        assertTrue(offer(2, healthy()))
        assertTrue(offer(3, unsure(0.5f)))
        assertTrue(offer(4, unsure(0.9f)))
        assertTrue(offer(5, healthy(), selected = true))
        assertTrue(offer(6, healthy()))
        selector.markChosen(6)
        val frames = selector.select()
        assertEquals(listOf(5, 6, 4, 3, 2, 1), frames.map { it.id })
        assertEquals(listOf(true, true, false, false, true, false), frames.map { it.audit })
    }

    @Test
    fun everyCollectedLeafIsSentAndTheNinthIsRefused() {
        for (id in 1..8) assertTrue(offer(id, healthy()))
        assertFalse(offer(9, unsure(1f), selected = true))
        assertEquals((1..8).toList(), selector.select().map { it.id })
        // A better photo of a leaf that is already in needs no free place.
        val ledger = unsure(0.5f)
        selector.clear()
        for (id in 1..7) offer(id, healthy())
        offer(8, ledger)
        ledger.add(2L, 320, 0.5f, 0L)
        assertTrue(offer(8, ledger, 2L))
        assertEquals(8, selector.select().size)
    }

    @Test
    fun aLeafSeenOnceIsSentAndItsAnswerBelongsToItsBestPhoto() {
        val ledger = EvidenceLedger().apply { add(1L, 320, 0.01f, 0L) }
        offer(1, ledger)
        assertTrue(selector.select().single().audit)
        ledger.add(2L, 240, 0.01f, -1L)
        val audit = selector.select().single()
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

    private fun side(id: Int, at: Box = box) = LeafPhoto(byteArrayOf(id.toByte()), at, 800, 600)

    @Test
    fun aLeafIsSentFromUpToThreeSidesAndTheAnswerCountsForItsPhoto() {
        val ledger = unsure()
        offer(1, ledger)
        // The answer is about the right half of the second photo.
        val right = Box(0.5f, 0.1f, 1f, 0.9f)
        selector.keepSides(1, listOf(side(4, right), side(5), side(6)))
        val leaf = selector.select().single()
        assertEquals(3, leaf.photoCount)
        assertArrayEquals(jpeg, leaf.jpegAt(0))
        assertArrayEquals(byteArrayOf(5), leaf.jpegAt(2))
        assertEquals(right, leaf.boxAt(1))
        // Its region covers most of a photo whose target is the right half only.
        assertFalse(leaf.apply(response().copy(views = LiveViews(judged = 3, agree = 3, lead = 1))))
        assertTrue(leaf.apply(response().copy(views = LiveViews(judged = 3, agree = 3, lead = 2))))
    }

    @Test
    fun aBetterPhotoKeepsTheOtherSidesAndADroppedLeafFreesItsPlace() {
        val ledger = unsure(0.5f)
        offer(1, ledger)
        selector.keepSides(1, listOf(side(4), LeafPhoto(byteArrayOf(), box, 800, 600)))
        ledger.add(2L, 320, 0.5f, 0L)
        assertTrue(offer(1, ledger, 2L))
        assertEquals(2, selector.select().single().photoCount)
        selector.keepSides(9, listOf(side(4)))
        for (id in 2..8) offer(id, healthy())
        selector.markChosen(1)
        selector.drop(1)
        assertTrue(offer(9, unsure()))
        assertEquals(9, selector.select().first().id)
        assertEquals(8, selector.select().size)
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
