package com.plantdiseases.app.ui.live

import android.app.Application
import android.view.LayoutInflater
import android.view.View
import androidx.appcompat.view.ContextThemeWrapper
import androidx.core.view.isVisible
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveScanRecord
import com.plantdiseases.app.data.model.PredictionSet
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.util.DiseaseLabels
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveProblem
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.ReviewStage
import com.plantdiseases.app.util.live.combineLiveVerdict
import com.plantdiseases.app.util.live.liveAnswer
import com.plantdiseases.app.util.live.liveScanLeaf
import com.plantdiseases.app.util.live.resultBox
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveResultContentTest {
    private val context = ContextThemeWrapper(
        ApplicationProvider.getApplicationContext<Application>(),
        R.style.Theme_PlantDiseases,
    )
    private val binding = ActivityLiveResultBinding.inflate(LayoutInflater.from(context))
    private val plant = binding.plantPage
    private val leaf = binding.leafPage
    private val content = LiveResultContent(context)
    private val spots = liveAnswer("leaf_spot", 0.9f, "frontier").copy(
        diseaseName = "Leaf spot",
        diseaseNameRu = "Leaf spot",
        description = "Leaf description",
        treatment = listOf("Treatment step"),
        prevention = listOf("Prevention step"),
    )
    private val blurry = AnalysisResponse(
        warnings = listOf("blurry_image"),
        abstained = true,
        abstentionReason = "image_quality",
        verdictStatus = "abstained",
    )
    private val accepted = LiveLeafRow(8, spots, true, resultBox)
    private val rejected = LiveLeafRow(9, blurry, false, resultBox)

    @Test
    fun thePlantPageShowsAShareOfLeavesAndRebindingARejectedLeafRemovesCare() {
        content.plant(plant, combineLiveVerdict(listOf(accepted, rejected)))
        assertThat(plant.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(plant.status.measureValue.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_count_of, 1, 2))
        assertThat(plant.status.noticeTitle.text.toString())
            .isEqualTo("Could not judge 1 leaf.")
        assertThat(plant.plan.visibility).isEqualTo(View.VISIBLE)
        assertThat(plant.plan.isCurePlan).isTrue()
        assertThat(plant.treatment.text.toString()).contains("Treatment step")

        content.leaf(leaf, accepted)
        assertThat(leaf.status.measureValue.text.toString())
            .isEqualTo(context.getString(R.string.confidence_format, 90))
        assertThat(leaf.status.summary.text.toString()).contains("Frontier")
        assertThat(leaf.treatmentCard.visibility).isEqualTo(View.VISIBLE)
        assertThat(leaf.alternativesCard.visibility).isEqualTo(View.VISIBLE)

        content.leaf(leaf, rejected)
        assertThat(leaf.status.finding.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_could_not_judge))
        assertThat(leaf.description.text.toString()).isEqualTo(context.getString(R.string.warning_blurry_image))
        assertThat(leaf.status.measureRow.visibility).isEqualTo(View.GONE)
        assertThat(leaf.status.appearance.visibility).isEqualTo(View.GONE)
        for (card in listOf(leaf.plan, leaf.treatmentCard, leaf.preventionCard, leaf.alternativesCard)) {
            assertThat(card.visibility).isEqualTo(View.GONE)
        }
        assertThat(leaf.symptomChecker.visibility).isEqualTo(View.VISIBLE)
    }

    @Test
    fun theTwoPagesBindIndependently() {
        val healthy = LiveLeafRow(1, liveAnswer("healthy"), true, resultBox)
        content.plant(plant, combineLiveVerdict(listOf(healthy)))
        assertThat(plant.plan.isCurePlan).isFalse()
        val missing = LiveLeafRow(2, null, false, resultBox)
        content.leaf(leaf, missing)
        assertThat(plant.status.statusLabel.text.toString()).isEqualTo(context.getString(R.string.status_healthy))
        content.plant(plant, combineLiveVerdict(listOf(missing)))
        assertThat(plant.plan.visibility).isEqualTo(View.GONE)
        assertThat(plant.symptomChecker.visibility).isEqualTo(View.VISIBLE)
    }

    @Test
    fun aSavedScanRendersLikeTheOneInMemory() {
        val leaves = listOf(liveScanLeaf(8, resultBox, spots, true), liveScanLeaf(9, resultBox, blurry, false))
        val record = requireNotNull(LiveScanRecord.fromJson(LiveScanRecord(leaves = leaves).toJson()))
        val saved = LiveResultData(record.leaves, record.leaves.map { { null } })
        content.plant(plant, saved.combined)
        assertThat(plant.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(plant.status.measureValue.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_count_of, 1, 2))
        content.leaf(leaf, saved.rows[1])
        assertThat(leaf.description.text.toString()).isEqualTo(context.getString(R.string.warning_blurry_image))
        val text = content.shareText(saved, LiveSpecies("Ficus lyrata", null))
        assertThat(text).contains("Leaf spot, 1 of 2 leaves")
        assertThat(text).contains("1. Treatment step")
    }

    @Test
    fun anAmbiguousLeafShowsItsLikelyDiagnosisAndTheOtherPossibleOnes() {
        val answer = spots.copy(predictionSet = PredictionSet(classes = listOf("leaf_spot", "pests")))
        val row = LiveLeafRow(8, answer, false, resultBox)
        content.leaf(leaf, row)
        assertThat(leaf.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(leaf.status.noticeTitle.text.toString()).isEqualTo(context.getString(R.string.live_scan_ambiguous))
        assertThat(leaf.status.noticeBody.text.toString()).contains(requireNotNull(DiseaseLabels.displayName("pests", false)))
        assertThat(leaf.treatmentCard.visibility).isEqualTo(View.VISIBLE)
        content.plant(plant, combineLiveVerdict(listOf(row)))
        assertThat(plant.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(plant.status.noticeTitle.text.toString()).isEqualTo(context.getString(R.string.live_scan_likely))
    }

    private fun rows(healthy: Int, sick: Int, unclear: Int): List<LiveLeafRow> {
        val answers = List(healthy) { liveAnswer("healthy", 0.8f) } + List(sick) { spots } + List(unclear) { blurry }
        return answers.mapIndexed { index, answer -> LiveLeafRow(index, answer, answer !== blurry, resultBox) }
    }

    @Test
    fun oneToEightLeavesOfEveryMixReadCorrectly() {
        for (total in 1..8) {
            for (healthy in 0..total) {
                for (sick in 0..total - healthy) {
                    val unclear = total - healthy - sick
                    val result = combineLiveVerdict(rows(healthy, sick, unclear))
                    content.plant(plant, result)
                    val name = when {
                        sick > 0 -> "Leaf spot"
                        healthy == 0 || healthy < unclear -> context.getString(R.string.live_scan_result_uncertain)
                        total == 1 -> "The leaf looks healthy"
                        healthy == total -> "All checked leaves look healthy"
                        else -> context.getString(R.string.live_scan_judged_healthy)
                    }
                    val value = when {
                        total == 1 && sick == 1 -> "90%"
                        total == 1 && healthy == 1 -> "80%"
                        sick > 0 -> "$sick of $total"
                        else -> "$healthy of $total"
                    }
                    val mix = "$healthy healthy, $sick sick, $unclear unclear"
                    assertWithMessage(mix).that(plant.status.finding.text.toString()).isEqualTo(name)
                    assertWithMessage(mix).that(plant.status.measureValue.text.toString()).isEqualTo(value)
                    assertWithMessage(mix).that(plant.status.healthyRow.isVisible).isEqualTo(sick > 0 && healthy > 0)
                    assertWithMessage(mix).that(plant.status.notice.isVisible).isEqualTo(unclear > 0)
                    assertWithMessage(mix).that(plant.diseasesCard.isVisible).isEqualTo(sick > 0)
                }
            }
        }
    }

    @Test
    fun aFindingOnOneLeafHasNoAverageAndAnUncertainOneIsOnlyPossible() {
        val certain = combineLiveVerdict(rows(healthy = 2, sick = 1, unclear = 0))
        assertThat(content.finding(certain.diseases.single(), 3)).isEqualTo("90% confidence, 1 of 3 leaves")
        content.plant(plant, certain)
        assertThat(plant.diseasesTitle.text.toString()).isEqualTo(context.getString(R.string.live_scan_diseases_found))
        assertThat(plant.status.healthyValue.text.toString()).isEqualTo("2 of 3")
        content.plant(plant, combineLiveVerdict(listOf(LiveLeafRow(1, liveAnswer("leaf_spot", 0.6f), false, resultBox))))
        assertThat(plant.diseasesTitle.text.toString()).isEqualTo("Possible problems")
    }

    @Test
    fun theWaitNamesTheStepAndOnlyTheUploadHasAMeasuredBar() {
        content.checking(plant, ReviewStage.SENDING, 8)
        assertThat(plant.status.finding.text.toString()).isEqualTo("Sending 8 photos")
        assertThat(plant.status.measureBar.isVisible).isTrue()
        assertThat(plant.status.checkProgress.isVisible).isFalse()
        content.checking(plant, ReviewStage.CHECKING, 1)
        assertThat(plant.status.finding.text.toString()).isEqualTo("The server is checking 1 leaf")
        assertThat(plant.status.measureBar.isVisible).isFalse()
        assertThat(plant.status.checkProgress.isVisible).isTrue()
        assertThat(plant.waitingCard.isVisible).isTrue()
        content.checking(plant, ReviewStage.CHECKING_LONG, 1)
        assertThat(plant.status.summary.text.toString()).isEqualTo(context.getString(R.string.live_scan_checking_long))
        content.plant(plant, combineLiveVerdict(listOf(accepted)))
        assertThat(plant.waitingCard.isVisible).isFalse()
        assertThat(plant.status.checkProgress.isVisible).isFalse()
    }

    @Test
    fun aFailedCheckSaysWhatHappenedAndKeepsThePhotosOnlyWhileTheyCanBeSent() {
        val titles = LiveProblem.entries.map { problem ->
            content.checking(plant, ReviewStage.CHECKING, 3)
            content.failed(plant, problem, content.problemTitle(problem), content.problemBody(problem))
            assertThat(plant.status.checkProgress.isVisible).isFalse()
            assertThat(plant.status.measureBar.isVisible).isFalse()
            assertThat(plant.status.summary.text.toString()).isEqualTo(content.problemBody(problem))
            assertThat(plant.waitingCard.isVisible).isEqualTo(problem.canResend)
            plant.status.finding.text.toString()
        }
        // The account limit normally brings its own text, so it may share the general one.
        assertThat(titles.toSet()).hasSize(LiveProblem.entries.size - 1)
    }

    @Test
    fun aScanWithoutAVerdictCanStillBeShared() {
        val leaves = listOf(liveScanLeaf(9, resultBox, blurry, false), liveScanLeaf(3, resultBox, null, false))
        val text = content.shareText(LiveResultData(leaves, leaves.map { { null } }), null)
        assertThat(text).contains(context.getString(R.string.live_scan_result_uncertain))
        assertThat(text).contains(context.getString(R.string.warning_blurry_image_title))
        assertThat(text).contains(context.getString(R.string.live_scan_unknown_reason))
    }
}
