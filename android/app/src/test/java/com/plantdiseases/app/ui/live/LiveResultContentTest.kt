package com.plantdiseases.app.ui.live

import android.app.Application
import android.view.LayoutInflater
import android.view.View
import androidx.appcompat.view.ContextThemeWrapper
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveScanRecord
import com.plantdiseases.app.data.model.PredictionSet
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.util.DiseaseLabels
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveComparison
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveLeafShare
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.ResendState
import com.plantdiseases.app.util.live.combineLiveVerdict
import com.plantdiseases.app.util.live.liveAnswer
import com.plantdiseases.app.util.live.liveLeafView
import com.plantdiseases.app.util.live.liveScanLeaf
import com.plantdiseases.app.util.live.resultBox
import com.plantdiseases.app.util.live.row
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
            .isEqualTo(context.getString(R.string.live_scan_one_unresolved))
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
        val saved = LiveResultData(
            record.leaves,
            record.leaves.map { { null } },
            species = LiveSpecies("Ficus lyrata", null),
        )
        content.plant(plant, saved.combined)
        assertThat(plant.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(plant.status.measureValue.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_count_of, 1, 2))
        content.leaf(leaf, saved.rows[1])
        assertThat(leaf.description.text.toString()).isEqualTo(context.getString(R.string.warning_blurry_image))
        val text = content.shareText(saved)
        assertThat(text).contains("Ficus lyrata")
        assertThat(text).contains("Leaf spot, 1 of 2 leaves")
        assertThat(text).doesNotContain("not certain")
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
        assertThat(leaf.status.statusLabel.text.toString()).isEqualTo("Possible disease")
        content.plant(plant, combineLiveVerdict(listOf(row)))
        assertThat(plant.status.statusLabel.text.toString()).isEqualTo("Possible disease")
        assertThat(plant.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(plant.status.noticeTitle.text.toString()).isEqualTo(context.getString(R.string.live_scan_likely))
    }

    @Test
    fun aScanWithoutAVerdictCanStillBeShared() {
        val leaves = listOf(liveScanLeaf(9, resultBox, blurry, false), liveScanLeaf(3, resultBox, null, false))
        val text = content.shareText(LiveResultData(leaves, leaves.map { { null } }))
        assertThat(text).contains(context.getString(R.string.live_scan_result_uncertain))
        assertThat(text).contains(context.getString(R.string.warning_blurry_image_title))
        assertThat(text).contains(context.getString(R.string.live_scan_unknown_reason))
    }

    /** Leaves 8 and 9 of a pass that is still being checked. Leaf 8 has its answer. */
    private fun halfChecked() = LiveResultData(
        leaves = listOf(liveScanLeaf(8, resultBox, spots, true), liveScanLeaf(9, resultBox, null, false)),
        photos = List(2) { { null } },
        pending = setOf(9),
        complete = false,
    )

    @Test
    fun theCheckShowsItsProgressAndNoVerdictBeforeTheLastLeaf() {
        val data = halfChecked()
        content.checking(plant, data, ResendState.NONE)
        assertThat(plant.status.finding.text.toString()).isEqualTo("Checked 1 of 2")
        assertThat(plant.status.checkProgress.visibility).isEqualTo(View.VISIBLE)
        for (view in listOf(plant.status.measureRow, plant.status.facts, plant.status.action, plant.symptomChecker)) {
            assertThat(view.visibility).isEqualTo(View.GONE)
        }
        assertThat(content.title(0, data.rows[0])).isEqualTo("Leaf 1, Leaf spot")
        assertThat(content.title(1, data.rows[1])).isEqualTo("Leaf 2, Checking")
        assertThat(content.detail(data.rows[1])).isEmpty()

        content.leaf(leaf, data.rows[1])
        assertThat(leaf.status.finding.text.toString()).isEqualTo(context.getString(R.string.live_scan_leaf_checking))
        assertThat(leaf.status.checkProgress.visibility).isEqualTo(View.VISIBLE)
        assertThat(leaf.status.notice.visibility).isEqualTo(View.GONE)
        assertThat(leaf.symptomChecker.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun aPassThatCouldNotBeSentKeepsItsProgressAndOffersToSendItAgain() {
        val data = halfChecked()
        content.checking(plant, data, ResendState.OFFERED)
        assertThat(plant.status.finding.text.toString()).isEqualTo("Checked 1 of 2")
        assertThat(plant.status.statusLabel.text.toString()).isEqualTo(context.getString(R.string.live_scan_paused))
        assertThat(plant.status.summary.text.toString()).isEqualTo(context.getString(R.string.live_scan_resend_note))
        assertThat(plant.status.checkProgress.visibility).isEqualTo(View.GONE)
        assertThat(plant.status.action.visibility).isEqualTo(View.VISIBLE)
        assertThat(plant.status.action.text.toString()).isEqualTo("Send again")

        content.checking(plant, data, ResendState.WAITING_FOR_NETWORK)
        assertThat(plant.status.summary.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_waiting_for_network))
        assertThat(plant.status.action.visibility).isEqualTo(View.VISIBLE)

        content.plant(plant, combineLiveVerdict(listOf(accepted)))
        assertThat(plant.status.action.visibility).isEqualTo(View.GONE)
        assertThat(plant.status.checkProgress.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun twoPhotosThatDisagreeAreExplainedAndTheDiseaseReachesThePlantAndTheSharedText() {
        val healthy = liveAnswer("healthy", 0.95f)
        val twice = liveScanLeaf(8, resultBox, spots, true, second = liveLeafView(resultBox, healthy, true))
        val row = twice.row()
        content.leaf(leaf, row)
        assertThat(leaf.status.finding.text.toString()).isEqualTo(context.getString(R.string.status_healthy))
        assertThat(leaf.status.statusLabel.text.toString())
            .isEqualTo(context.getString(R.string.status_uncertain_healthy))
        assertThat(leaf.status.noticeTitle.text.toString()).isEqualTo(context.getString(R.string.live_scan_disagree))
        assertThat(leaf.status.noticeBody.text.toString())
            .contains(requireNotNull(DiseaseLabels.displayName("leaf_spot", false)))

        content.plant(plant, combineLiveVerdict(listOf(row)))
        assertThat(plant.status.finding.text.toString()).isEqualTo("Leaf spot")
        assertThat(plant.status.statusLabel.text.toString()).isEqualTo("Possible disease")
        val text = content.shareText(LiveResultData(listOf(twice), List(1) { { null } }))
        assertThat(text).contains("Leaf spot, 1 of 1 leaf, not certain")
        assertThat(text).contains(context.getString(R.string.live_scan_likely))
    }

    @Test
    fun anUncertainDiseaseBesideACertainOneIsMarkedInTheSharedText() {
        val weak = liveAnswer("pests", 0.6f).copy(diseaseName = "Pests")
        val leaves = listOf(liveScanLeaf(1, resultBox, spots, true)) +
            (2..4).map { liveScanLeaf(it, resultBox, weak, false) }
        val data = LiveResultData(leaves, leaves.map { { null } })
        val lines = content.shareText(data).lines()
        assertThat(lines).contains("Leaf spot, 1 of 4 leaves")
        assertThat(lines).contains("Pests, 3 of 4 leaves, not certain")
        assertThat(lines).doesNotContain(context.getString(R.string.live_scan_likely))
    }

    @Test
    fun onlyACertainAnswerColoursALeafRedOrGreen() {
        fun outline(key: String, score: Float, sure: Boolean) =
            LiveLeafRow(1, liveAnswer(key, score), sure, resultBox).outlineState()
        assertThat(outline("pests", 0.9f, true)).isEqualTo(LeafState.DISEASED)
        assertThat(outline("healthy", 0.9f, true)).isEqualTo(LeafState.HEALTHY)
        assertThat(outline("pests", 0.6f, false)).isEqualTo(LeafState.UNSURE)
        assertThat(outline("healthy", 0.6f, false)).isEqualTo(LeafState.UNSURE)
        assertThat(LiveLeafRow(1, null, false, resultBox, pending = true).outlineState()).isEqualTo(LeafState.SEEN)
    }

    @Test
    fun aServerWarningIsShownOnlyBesideAnAnswer() {
        content.leaf(leaf, rejected)
        assertThat(leaf.warningCard.visibility).isEqualTo(View.GONE)
        val caveat = spots.copy(warnings = listOf("viral_variegation_caveat"))
        content.leaf(leaf, LiveLeafRow(8, caveat, false, resultBox))
        assertThat(leaf.warningCard.visibility).isEqualTo(View.VISIBLE)
        assertThat(leaf.status.notice.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun theFactsNameTheDamagedPartAndCompareTwoScansWithTheirUnclearLeaves() {
        val leaves = (1..3).map { liveScanLeaf(it, resultBox, spots, true, band = 2) } +
            liveScanLeaf(4, resultBox, liveAnswer("healthy"), true, band = 0)
        val photos = leaves.map { { null } }
        val data = LiveResultData(leaves, photos)
        content.plant(plant, data.combined)
        assertThat(plant.status.facts.visibility).isEqualTo(View.GONE)
        content.facts(plant, data, null)
        assertThat(plant.status.facts.text.toString()).isEqualTo("Mostly on the lower leaves")

        val comparison = LiveComparison(LiveLeafShare(3, 8, 1), LiveLeafShare(2, 6, 0), 0L)
        content.facts(plant, LiveResultData(leaves.take(1), photos.take(1)), comparison)
        val lines = plant.status.facts.text.toString().lines()
        assertThat(lines).hasSize(2)
        assertThat(lines[0]).startsWith("Affected leaves: 3 of 8, 1 unclear. On ")
        assertThat(lines[0]).endsWith(": 2 of 6.")
        assertThat(lines[1]).isEqualTo(context.getString(R.string.live_scan_compared_note))

        content.facts(plant, LiveResultData(leaves.take(1), photos.take(1)), null)
        assertThat(plant.status.facts.visibility).isEqualTo(View.GONE)
    }

    @Test
    fun aLeafOffersBothItsPhotosAndEachKeepsItsOwnBox() {
        val side = Box(0f, 0f, 0.5f, 0.5f)
        val leaves = listOf(
            liveScanLeaf(8, resultBox, spots, true, second = liveLeafView(side, spots, true)),
            liveScanLeaf(9, resultBox, spots, true),
        )
        val data = LiveResultData(
            leaves,
            photos = listOf({ byteArrayOf(1) }, { byteArrayOf(2) }),
            secondPhotos = listOf({ byteArrayOf(11) }, null),
        )
        val both = data.leafPhotos(0)
        assertThat(both.map { it.load()?.single()?.toInt() }).containsExactly(1, 11).inOrder()
        assertThat(both.map { it.box }).containsExactly(resultBox, side).inOrder()
        assertThat(data.leafPhotos(1).map { it.load()?.single()?.toInt() }).containsExactly(2)
    }
}
