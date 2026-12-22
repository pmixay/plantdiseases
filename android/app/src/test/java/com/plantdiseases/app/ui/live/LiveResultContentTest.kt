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
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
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

    @Test
    fun aScanWithoutAVerdictCanStillBeShared() {
        val leaves = listOf(liveScanLeaf(9, resultBox, blurry, false), liveScanLeaf(3, resultBox, null, false))
        val text = content.shareText(LiveResultData(leaves, leaves.map { { null } }), null)
        assertThat(text).contains(context.getString(R.string.live_scan_result_uncertain))
        assertThat(text).contains(context.getString(R.string.warning_blurry_image_title))
        assertThat(text).contains(context.getString(R.string.live_scan_unknown_reason))
    }
}
