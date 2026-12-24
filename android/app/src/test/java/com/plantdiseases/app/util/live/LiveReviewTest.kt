package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Three photos of two leaves: leaf 1, leaf 2, and leaf 1 from a second side. */
class LiveReviewTest {
    private val pests = liveAnswer("pests")
    private val healthy = liveAnswer("healthy")

    private val review = LiveReview(
        LiveSessionReport("test", 500L, 3, 5.0, 0),
        LiveCandidates().apply {
            val vote = mapOf("healthy" to 0.1f, "pests" to 0.9f)
            val turned = EvidenceLedger()
            turned.observe(100L, vote, Quality(400, 200.0, 0.5f), false, pose = LeafPose(0f, 1f))
            offer(1, turned, 100L, resultBox, byteArrayOf(1))
            turned.observe(200L, vote, Quality(200, 200.0, 0.5f), false, pose = LeafPose(60f, 1f))
            offer(1, turned, 200L, resultBox, byteArrayOf(11))
            val single = EvidenceLedger()
            single.observe(300L, vote, Quality(400, 200.0, 0.5f), false)
            offer(2, single, 300L, resultBox, byteArrayOf(2))
            markBand(1, 2)
        },
    )

    private fun answer(vararg results: AnalysisResponse): LiveResultData {
        assertEquals(listOf(1 to 0, 2 to 0, 1 to 1), review.begin().map { it.id to it.view })
        assertTrue(review.merge(LiveConfirmation(true, results.toList())))
        return review.result(null)
    }

    @Test
    fun aSecondPhotoBelongsToItsLeafAndIsNotAnotherLeaf() {
        val data = answer(pests, healthy, pests)
        assertEquals(listOf(1, 2), data.rows.map { it.id })
        assertEquals(2, data.combined.checked)
        assertEquals(listOf(LeafState.DISEASED, LeafState.HEALTHY), data.rows.map { it.outline })
        assertEquals(2, data.rows.first().band)
        assertArrayEquals(byteArrayOf(1), data.photo(0)())
        assertArrayEquals(byteArrayOf(11), data.secondPhotos.first()?.invoke())
        assertNull(data.secondPhotos.last())
        assertEquals("pests", review.answer(1)?.classKey)
    }

    @Test
    fun twoPhotosThatNameDifferentClassesLeaveTheLeafUncertain() {
        val data = answer(pests, healthy, healthy)
        assertEquals(LeafState.UNSURE, data.rows.first().outline)
        assertEquals(UnresolvedReason.DISAGREE, data.rows.first().reason)
        assertNull(review.answer(1))
    }

    @Test
    fun aClearSecondPhotoAnswersForAnUnusableFirstOne() {
        val data = answer(pests.copy(abstained = true), healthy, pests)
        assertEquals(LeafState.DISEASED, data.rows.first().outline)
        assertEquals(1, data.rows.first().view)
        assertArrayEquals(byteArrayOf(11), data.photo(0)())
    }

    @Test
    fun answersShowLeafByLeafButThePlantWaitsForAllOfThem() {
        assertFalse(review.receive(0, pests))
        review.begin()
        assertTrue(review.receive(2, pests))
        assertFalse(review.receive(3, pests))
        val data = review.result(null)
        assertEquals(listOf(false, true), data.rows.map { it.waiting })
        assertEquals(1, data.answered)
        assertFalse(data.complete)
        assertNull(data.band)
        assertNull(review.answer(1))
    }

    @Test
    fun aLostStreamKeepsItsAnswersWithoutAPlantVerdict() {
        review.begin()
        review.receive(0, pests)
        assertFalse(review.merge(null))
        assertFalse(review.receive(1, healthy))
        val data = review.result(null)
        assertFalse(data.complete)
        assertEquals(listOf("pests", null), data.rows.map { it.answer?.classKey })
        assertFalse(data.rows.any { it.waiting })
    }
}
