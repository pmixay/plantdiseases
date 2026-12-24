package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.PredictionSet
import com.plantdiseases.app.data.model.TopKEntry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

internal val resultBox = Box(0.1f, 0.1f, 0.9f, 0.9f)

internal fun liveAnswer(key: String, score: Float = 0.85f, family: String = "gamma"): AnalysisResponse {
    val region = DetectionRegion(80, 60, 640, 480)
    val other = if (key == "healthy") "pests" else "healthy"
    return AnalysisResponse(
        requestedFamily = family,
        family = family,
        verdictStatus = "accepted",
        classKey = key,
        diseaseName = key,
        confidence = score,
        isHealthy = key == "healthy",
        allProbs = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith {
            when (it) {
                key -> score
                other -> 1f - score
                else -> 0f
            }
        },
        topK = listOf(TopKEntry(key, score)),
        detection = Detection(
            isDiseased = key != "healthy",
            imageWidth = 800,
            imageHeight = 600,
            primaryRegion = region,
            regions = listOf(region),
        ),
    )
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveResultModelTest {
    private val healthy = liveAnswer("healthy")
    private val spots = liveAnswer("leaf_spot")

    private fun combine(vararg responses: AnalysisResponse?) = combineLiveVerdict(
        responses.mapIndexed { index, answer -> LiveLeafRow(index, answer, true, resultBox) },
    )

    @Test
    fun allHealthyUsesTheStrongestAcceptedHealthyAnswerForCare() {
        val best = liveAnswer("healthy", 0.95f)
        val result = combine(healthy, best)
        assertSame(best, result.main)
        assertEquals(2, result.healthy)
        assertEquals(0, result.unresolved)
        assertTrue(result.diseases.isEmpty())
    }

    @Test
    fun mixedLeavesUseTheMostFrequentDiseaseAndItsBestThumbnail() {
        val best = liveAnswer("leaf_spot", 0.90f)
        val result = combine(spots, healthy, liveAnswer("pests", 0.99f), best, null)
        assertSame(best, result.main)
        assertEquals(5, result.checked)
        assertEquals(4, result.accepted)
        assertEquals(1, result.healthy)
        assertEquals(1, result.unresolved)
        assertEquals(listOf("leaf_spot", "pests"), result.diseases.map { it.classKey })
        assertEquals(listOf(2, 1), result.diseases.map { it.count })
        assertEquals(3, result.diseases.first().bestLeafId)
    }

    @Test
    fun tiedCountsUseTheMeanNotTheHighestIndividualConfidence() {
        val pests = liveAnswer("pests", 0.90f)
        val result = combine(liveAnswer("leaf_spot", 0.99f), pests, liveAnswer("leaf_spot", 0.75f), pests)
        assertSame(pests, result.main)
        assertSame(spots, combine(spots, liveAnswer("pests")).main)
    }

    @Test
    fun missingMajorityPreventsHealthyButCannotHideDisease() {
        assertNull(combine(healthy, null, null).main)
        assertSame(healthy, combine(healthy, null).main)
        assertSame(spots, combine(spots, null, null).main)
        assertNull(combine(null, null).main)
        assertEquals(2, combine(null, null).unresolved)
    }

    @Test
    fun weakAnswersAreShownAsUncertainAndRejectedVotesNeverBecomeFindings() {
        val result = combine(
            healthy.copy(warnings = listOf("uncertain_healthy")),
            spots.copy(abstained = true),
            spots.copy(verdictStatus = "abstained"),
            spots.copy(verdictStatus = "rejected"),
            spots.copy(predictionSet = PredictionSet(listOf("leaf_spot", "healthy"))),
            healthy.copy(warnings = listOf("blurry_image")),
            liveAnswer("not_a_plant"),
            liveAnswer("pests", 0.70f),
            spots.copy(classKey = "pests"),
        )
        assertEquals(6, result.unresolved)
        assertEquals(3, result.accepted)
        assertEquals(1, result.healthy)
        assertEquals(listOf("leaf_spot", "pests"), result.diseases.map { it.classKey })
        assertTrue(result.diseases.none { it.certain })
        assertEquals("leaf_spot", result.main?.classKey)
        assertTrue(result.uncertain)
    }

    @Test
    fun certainAnswersOutrankMoreFrequentUncertainOnes() {
        val weakPests = liveAnswer("pests", 0.70f)
        val certain = combine(weakPests, weakPests, spots)
        assertSame(spots, certain.main)
        assertFalse(certain.uncertain)
        assertEquals(listOf("leaf_spot", "pests"), certain.diseases.map { it.classKey })
        val healthyLed = combine(healthy, healthy, weakPests)
        assertSame(healthy, healthyLed.main)
        assertEquals(listOf(false), healthyLed.diseases.map { it.certain })
        val weakHealthy = healthy.copy(warnings = listOf("uncertain_healthy"))
        val weak = combine(weakHealthy, weakHealthy, weakPests)
        assertSame(weakHealthy, weak.main)
        assertTrue(weak.uncertain)
        assertSame(weakPests, combine(weakHealthy, weakPests).main)
    }

    @Test
    fun aHealthyVerdictKeepsUncertainDiseasesOffTheGalleryCard() {
        val leaves = listOf(
            liveScanLeaf(1, resultBox, healthy, true),
            liveScanLeaf(2, resultBox, healthy, true),
            liveScanLeaf(3, resultBox, liveAnswer("pests", 0.70f), false),
        )
        val saved = liveScanEntity("pass", leaves, null, 1L)
        assertEquals("healthy", saved.classKey)
        assertEquals(0, saved.diseaseCount)
        assertEquals(0, saved.affected)
    }

    @Test
    fun rowsKeepFamilyButHideUnacceptedClassAndConfidence() {
        val second = liveAnswer("pests", 0.93f, "frontier")
        val row = LiveLeafRow(8, second, true, resultBox)
        assertEquals(LeafState.DISEASED, row.state)
        assertSame(second, row.answer)
        assertEquals("frontier", row.family)
        assertEquals(second.confidence, requireNotNull(row.confidence), 0f)
        assertSame(second, combine(healthy, second).main)
        val rejected = LiveLeafRow(8, second.copy(warnings = listOf("nap_ood_gated")), true, resultBox)
        assertNull(rejected.answer)
        assertNull(rejected.confidence)
        assertEquals("frontier", rejected.family)
        assertEquals("ood", rejected.abstention)
        assertEquals(UnresolvedReason.ABSTAINED, rejected.reason)
        assertEquals(LeafState.UNSURE, rejected.state)
        val weak = spots.copy(warnings = listOf("low_confidence"))
        val shown = LiveLeafRow(4, weak, false, resultBox)
        assertEquals(UnresolvedReason.WARNING, shown.reason)
        assertSame(weak, shown.answer)
        assertFalse(shown.certain)
        assertEquals(UnresolvedReason.MISSING, LiveLeafRow(4, null, false, resultBox).reason)
    }

    @Test
    fun suspectedClassIsACaveatThatMakesAHealthyVerdictUncertain() {
        val warning = listOf("disease_suspected:pests")
        val warned = healthy.copy(warnings = warning)
        val row = LiveLeafRow(1, warned, true, resultBox)
        assertTrue(row.showSuspected)
        assertSame(warned, row.answer)
        assertFalse(row.certain)
        assertFalse(LiveLeafRow(1, warned.copy(verdictStatus = "rejected"), true, resultBox).showSuspected)
        assertFalse(LiveLeafRow(1, warned.copy(abstained = true), true, resultBox).showSuspected)
        assertFalse(LiveLeafRow(1, spots.copy(warnings = warning), true, resultBox).showSuspected)
        val result = combine(warned, spots.copy(familyFallbackReason = "unavailable"))
        assertSame(warned, result.main)
        assertTrue(result.uncertain)
        assertEquals(1, result.unresolved)
    }

    @Test
    fun staleOrUnattributableFrameCannotGiveADiagnosis() {
        val detection = requireNotNull(spots.detection)
        val crowded = spots.copy(detection = detection.copy(regions = detection.regions + detection.regions))
        assertNull(LiveLeafRow(1, crowded, true, Box(0.1f, 0.1f, 0.8f, 0.8f)).answer)
        assertNull(LiveLeafRow(1, healthy, false, resultBox).answer)
        assertNull(LiveLeafRow(2, spots, true, Box(0f, 0f, 0.1f, 0.1f)).answer)
    }

    @Test
    fun onlyACertainAnswerColoursTheLeaf() {
        val weak = LiveLeafRow(1, liveAnswer("pests", 0.6f), false, resultBox)
        assertEquals(LeafState.DISEASED, weak.state)
        assertEquals(LeafState.UNSURE, weak.outline)
        val doubtful = LiveLeafRow(1, healthy.copy(warnings = listOf("uncertain_healthy")), false, resultBox)
        assertEquals(LeafState.HEALTHY, doubtful.state)
        assertEquals(LeafState.UNSURE, doubtful.outline)
        assertEquals(LeafState.DISEASED, LiveLeafRow(1, spots, true, resultBox).outline)
        assertEquals(LeafState.HEALTHY, LiveLeafRow(1, healthy, true, resultBox).outline)
    }

    @Test
    fun anAnswerAboutANeighbourNamesNoSuspectOnThisLeaf() {
        val warned = healthy.copy(warnings = listOf("uncertain_healthy", "disease_suspected:pests"))
        val row = LiveLeafRow(1, warned, false, Box(0f, 0f, 0.1f, 0.1f))
        assertNull(row.answer)
        assertFalse(row.showSuspected)
        assertEquals(UnresolvedReason.UNCONFIRMED, row.reason)
    }

    @Test
    fun aSecondPhotoBacksAClearAnswerButNeverMakesTwoWeakOnesClear() {
        fun row(first: AnalysisResponse?, second: AnalysisResponse?) = LiveLeafRow(
            1,
            first,
            first?.canConfirmLeaf(resultBox) == true,
            resultBox,
            liveLeafView(resultBox, second, second?.canConfirmLeaf(resultBox) == true),
        )

        val weak = liveAnswer("leaf_spot", 0.6f)
        val both = row(spots, liveAnswer("leaf_spot", 0.9f))
        assertTrue(both.certain)
        assertEquals(1, both.view)
        for (other in listOf(null, spots.copy(abstained = true), weak)) {
            val first = row(spots, other)
            assertTrue(first.certain)
            assertEquals(spots, first.answer)
            assertEquals(0, first.view)
            val second = row(other, spots)
            assertTrue(second.certain)
            assertEquals(spots, second.answer)
            assertEquals(1, second.view)
            assertNull(second.reason)
        }
        val twoWeak = row(weak, liveAnswer("leaf_spot", 0.7f))
        assertFalse(twoWeak.certain)
        assertEquals(0.7f, requireNotNull(twoWeak.confidence), 0f)
        assertEquals(UnresolvedReason.LOW_CONFIDENCE, twoWeak.reason)
        assertEquals(LeafState.UNSURE, twoWeak.outline)
    }

    @Test
    fun twoPhotosThatNameDifferentClassesLeaveTheLeafUncertain() {
        val clearPests = liveAnswer("pests", 0.95f)
        val weakPests = liveAnswer("pests", 0.6f)
        for ((other, strongest) in listOf(clearPests to clearPests, weakPests to spots)) {
            for ((first, second) in listOf(spots to other, other to spots)) {
                val row = LiveLeafRow(1, first, true, resultBox, liveLeafView(resultBox, second, true))
                assertFalse(row.certain)
                assertEquals(UnresolvedReason.DISAGREE, row.reason)
                assertEquals(strongest, row.answer)
                assertEquals(setOf("leaf_spot", "pests"), row.possible.toSet())
                assertEquals(LeafState.UNSURE, row.outline)
                assertTrue(combineLiveVerdict(listOf(row)).uncertain)
            }
        }
        // Weak and more confident, but about another class: the clear answer alone is not enough.
        val sure = liveAnswer("pests", 0.97f).copy(warnings = listOf("low_confidence"))
        val row = LiveLeafRow(1, spots, true, resultBox, liveLeafView(resultBox, sure, false))
        assertFalse(row.certain)
        assertEquals(sure, row.answer)
    }

    @Test
    fun aDiseaseOnOnePhotoOfALeafIsNotHiddenByTheHealthyOther() {
        val sure = liveAnswer("healthy", 0.95f)
        val pests = liveAnswer("pests", 0.93f)
        fun leaf(id: Int, first: AnalysisResponse, second: AnalysisResponse) =
            liveScanLeaf(id, resultBox, first, true, second = liveLeafView(resultBox, second, true))

        val single = liveScanLeaf(1, resultBox, healthy, true)
        for ((first, second) in listOf(sure to pests, pests to sure)) {
            val row = leaf(2, first, second).row()
            assertEquals(sure, row.answer)
            assertEquals(pests, row.vote)
            assertEquals(LeafState.DISEASED, row.state)
            assertEquals(LeafState.UNSURE, row.outline)

            val leaves = listOf(single, leaf(2, first, second))
            val even = combineLiveVerdict(leaves.map { it.row() })
            assertEquals("healthy", even.main?.classKey)
            assertTrue(even.uncertain)
            assertEquals(1, even.healthy)
            assertEquals(0, even.unresolved)
            val finding = even.diseases.single()
            assertEquals("pests", finding.classKey)
            assertFalse(finding.certain)
            assertEquals(0.93, finding.meanConfidence, 1e-3)
            assertTrue(liveScanEntity("pass", leaves, null, 1L).uncertain)

            val most = combineLiveVerdict((listOf(single) + List(3) { leaf(it + 2, first, second) }).map { it.row() })
            assertEquals(pests, most.main)
            assertEquals(3, most.diseases.single().count)
            assertTrue(most.uncertain)
        }
        // Both photos show a sick leaf. They only disagree about the disease.
        val sick = combineLiveVerdict(List(3) { LiveLeafRow(it, healthy, true, resultBox) } + leaf(9, spots, pests).row())
        assertEquals("healthy", sick.main?.classKey)
        assertTrue(sick.uncertain)
    }

    @Test
    fun aLeafWaitsUntilOnePhotoHasAUsableAnswer() {
        val waiting = LiveLeafRow(1, null, false, resultBox, pending = true)
        assertTrue(waiting.waiting)
        assertNull(waiting.reason)
        val second = liveLeafView(resultBox, null, false)
        val blurry = spots.copy(abstained = true)
        assertTrue(LiveLeafRow(1, blurry, false, resultBox, second, pending = true).waiting)
        assertFalse(LiveLeafRow(1, spots, true, resultBox, second, pending = true).waiting)
        val finished = LiveLeafRow(1, blurry, false, resultBox, second)
        assertFalse(finished.waiting)
        assertEquals(UnresolvedReason.ABSTAINED, finished.reason)
    }

    @Test
    fun theDamageHasAPlaceOnlyWhenOtherPartsWereCheckedToo() {
        fun rows(vararg leaves: Pair<AnalysisResponse, Int?>) = leaves.mapIndexed { index, (answer, band) ->
            LiveLeafRow(index, answer, answer.canConfirmLeaf(resultBox), resultBox, band = band)
        }

        val low = spots to 2
        val weakTop = liveAnswer("pests", 0.6f) to 0
        assertEquals(2, affectedBand(rows(low, low, low, healthy to 0)))
        assertEquals(2, affectedBand(rows(low, low, low, liveAnswer("pests") to 1)))
        assertNull(affectedBand(rows(low, low, low)))
        assertNull(affectedBand(rows(low, low, low, healthy to null)))
        assertNull(affectedBand(rows(low, low, low, weakTop)))
        assertNull(affectedBand(rows(low, low, healthy to 0)))
        assertNull(affectedBand(rows(low, low, low, spots to 0, spots to 1)))
        assertNull(affectedBand(rows(low, low, low, spots to null, spots to null, healthy to 0)))
    }

    @Test
    fun aComparisonCountsCertainAnswersAndNamesTheUnclearLeaves() {
        val weak = liveAnswer("pests", 0.7f)
        fun leaves(vararg answers: AnalysisResponse?) = answers.mapIndexed { index, answer ->
            liveScanLeaf(index, resultBox, answer, answer?.canConfirmLeaf(resultBox) == true)
        }

        fun rows(vararg answers: AnalysisResponse?) = leaves(*answers).map { it.row() }
        val saved = liveScanEntity("pass", leaves(spots, spots, weak, healthy), null, 5L)
        assertEquals(
            LiveComparison(LiveLeafShare(1, 3, 2), LiveLeafShare(2, 3, 1), 5L),
            compareLiveScans(rows(spots, healthy, healthy, weak, null), saved),
        )
        assertNull(compareLiveScans(rows(healthy), saved.copy(resultJson = "{")))
        assertNull(compareLiveScans(emptyList(), saved))
    }

    @Test
    fun leavesNobodyCouldJudgeNeverLookLikeAnImprovement() {
        val sick = List(5) { liveScanLeaf(it, resultBox, liveAnswer("pests"), true) }
        val before = liveScanEntity("pass", sick + List(3) { liveScanLeaf(it + 5, resultBox, healthy, true) }, null, 5L)
        val clear = LiveLeafRow(0, healthy, true, resultBox)
        for (answer in listOf(liveAnswer("pests", 0.7f), spots.copy(abstained = true), null)) {
            val unclear = List(7) { LiveLeafRow(it + 1, answer, false, resultBox) }
            assertNull(compareLiveScans(listOf(clear) + unclear, before))
            val earlier = List(7) { liveScanLeaf(it + 1, resultBox, answer, false) } + liveScanLeaf(0, resultBox, spots, true)
            assertNull(compareLiveScans(listOf(clear), liveScanEntity("pass", earlier, null, 5L)))
        }
    }

    @Test
    fun emptySampleHasNoVerdict() {
        val result = combine()
        assertNull(result.main)
        assertEquals(0, result.checked)
        assertEquals(0, result.accepted)
        assertEquals(0, result.unresolved)
    }
}
