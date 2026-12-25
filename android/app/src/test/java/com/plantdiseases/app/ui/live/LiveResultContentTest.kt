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
import com.plantdiseases.app.data.model.LiveViews
import com.plantdiseases.app.data.model.PredictionSet
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.util.DiseaseLabels
import com.plantdiseases.app.util.live.LiveComparison
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveLeafShare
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
        assertThat(text).contains("Ficus lyrata")
        assertThat(text).doesNotContain("not certain")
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
        assertThat(leaf.status.statusLabel.text.toString()).isEqualTo(context.getString(R.string.status_uncertain_disease))
        content.plant(plant, combineLiveVerdict(listOf(row)))
        assertThat(plant.status.statusLabel.text.toString()).isEqualTo(context.getString(R.string.status_uncertain_disease))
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

    /** Leaves 8 and 9 of a pass that is still being checked. Leaf 8 has its answer. */
    private fun halfChecked(checking: Boolean) = LiveResultData(
        leaves = listOf(liveScanLeaf(8, resultBox, spots, true), liveScanLeaf(9, resultBox, null, false)),
        photos = List(2) { { null } },
        complete = false,
        checking = checking,
    )

    @Test
    fun theFirstAnswerReplacesTheWaitingPhotosWithAMeasuredCountOfLeaves() {
        content.checking(plant, ReviewStage.CHECKING, 2, answered = 1)
        assertThat(plant.status.finding.text.toString()).isEqualTo("Checked 1 of 2")
        assertThat(plant.status.measureBar.isVisible).isTrue()
        assertThat(plant.status.measureBar.progress).isEqualTo(50)
        assertThat(plant.status.checkProgress.isVisible).isFalse()
        assertThat(plant.waitingCard.isVisible).isFalse()
        assertThat(plant.leavesCard.isVisible).isTrue()
        for (view in listOf(plant.status.measureRow, plant.status.facts, plant.status.notice, plant.symptomChecker)) {
            assertThat(view.isVisible).isFalse()
        }

        content.failed(plant, LiveProblem.NOT_SENT, "Not sent", "Send again")
        assertThat(plant.leavesCard.isVisible).isTrue()
        assertThat(plant.waitingCard.isVisible).isFalse()
    }

    @Test
    fun aLeafWaitsForItsAnswerWithoutBeingCalledUnclear() {
        val rows = halfChecked(checking = true).rows
        assertThat(content.title(0, rows[0])).isEqualTo("Leaf 1, Leaf spot")
        assertThat(content.title(1, rows[1]))
            .isEqualTo(context.getString(R.string.live_scan_leaf, 2, context.getString(R.string.live_scan_checking_label)))
        assertThat(content.detail(rows[1])).isEmpty()
        content.leaf(leaf, rows[1])
        assertThat(leaf.status.checkProgress.isVisible).isTrue()
        assertThat(leaf.status.notice.isVisible).isFalse()
        assertThat(leaf.symptomChecker.isVisible).isFalse()

        val ended = halfChecked(checking = false).rows[1]
        assertThat(content.title(1, ended)).contains(context.getString(R.string.live_scan_could_not_judge))
        content.leaf(leaf, ended)
        assertThat(leaf.status.checkProgress.isVisible).isFalse()
        assertThat(leaf.status.noticeTitle.text.toString()).isEqualTo(context.getString(R.string.live_scan_unknown_reason))
        assertThat(leaf.symptomChecker.isVisible).isTrue()
    }

    @Test
    fun aLeafSaysHowManyOfItsPhotosAgree() {
        fun summary(views: LiveViews?): String {
            content.leaf(leaf, LiveLeafRow(8, spots.copy(views = views), true, resultBox))
            return leaf.status.summary.text.toString()
        }
        assertThat(summary(null)).doesNotContain("sides")
        assertThat(summary(LiveViews(judged = 1))).doesNotContain("sides")
        assertThat(summary(LiveViews(3, 2, 0))).endsWith("Photos from different sides: 3, the same result in 2")
        // Frontier decided on one of them.
        assertThat(summary(LiveViews(3, null, 2))).endsWith("Photos from different sides: 3")

        val doubtful = spots.copy(views = LiveViews(3, 2, 0), warnings = listOf("views_disagree"))
        content.leaf(leaf, LiveLeafRow(8, doubtful, false, resultBox))
        assertThat(leaf.warningTitle.text.toString()).isEqualTo("The photos show different things")
    }

    @Test
    fun aServerWarningIsShownOnlyBesideAnAnswer() {
        content.leaf(leaf, rejected)
        assertThat(leaf.warningCard.isVisible).isFalse()
        content.leaf(leaf, LiveLeafRow(8, spots.copy(warnings = listOf("viral_variegation_caveat")), false, resultBox))
        assertThat(leaf.warningCard.isVisible).isTrue()
        assertThat(leaf.status.notice.isVisible).isFalse()
    }

    @Test
    fun anUncertainDiseaseBesideACertainOneIsMarkedInTheSharedText() {
        val weak = liveAnswer("pests", 0.6f).copy(diseaseName = "Pests")
        val leaves = listOf(liveScanLeaf(1, resultBox, spots, true)) + (2..4).map { liveScanLeaf(it, resultBox, weak, false) }
        val lines = content.shareText(LiveResultData(leaves, leaves.map { { null } }), null).lines()
        assertThat(lines).contains("Leaf spot, 1 of 4 leaves")
        assertThat(lines).contains("Pests, 3 of 4 leaves, not certain")
        assertThat(lines).doesNotContain(context.getString(R.string.live_scan_likely))
    }

    @Test
    fun theFactsNameTheDamagedPartAndCompareTwoScansWithTheirUnclearLeaves() {
        val leaves = (1..3).map { liveScanLeaf(it, resultBox, spots, true, band = 2) } +
            liveScanLeaf(4, resultBox, liveAnswer("healthy"), true, band = 0)
        val data = LiveResultData(leaves, leaves.map { { null } })
        content.plant(plant, data.combined)
        assertThat(plant.status.facts.isVisible).isFalse()
        content.facts(plant, data, null)
        assertThat(plant.status.facts.text.toString()).isEqualTo(context.getString(R.string.live_scan_band_lower))

        val one = LiveResultData(leaves.take(1), listOf({ null }))
        content.facts(plant, one, LiveComparison(LiveLeafShare(3, 8, 1), LiveLeafShare(2, 6, 0), 0L))
        val lines = plant.status.facts.text.toString().lines()
        assertThat(lines).hasSize(2)
        assertThat(Regex("\\d+").findAll(lines[0]).map { it.value }.toList()).containsAtLeast("3", "8", "1", "2", "6")
        assertThat(lines[1]).isEqualTo(context.getString(R.string.live_scan_compare_note))

        content.facts(plant, one, null)
        assertThat(plant.status.facts.isVisible).isFalse()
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
