package com.plantdiseases.app.ui.live

import android.app.Application
import android.view.LayoutInflater
import android.view.View
import android.widget.TextView
import androidx.appcompat.view.ContextThemeWrapper
import androidx.core.view.children
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultRowBinding
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.combineLiveVerdict
import com.plantdiseases.app.util.live.liveAnswer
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
    private val inflater = LayoutInflater.from(context)
    private val binding = ActivityLiveResultBinding.inflate(inflater)
    private val content = LiveResultContent(context)

    @Test
    fun plantReportsUnresolvedAndRebindingARejectedLeafRemovesCareAndGuide() {
        val response = liveAnswer("leaf_spot", 0.9f, "frontier").copy(
            diseaseName = "Leaf spot",
            diseaseNameRu = "Leaf spot",
            description = "Leaf description",
            treatment = listOf("Treatment step"),
            prevention = listOf("Prevention step"),
        )
        val accepted = LiveLeafRow(8, response, true, resultBox)
        val blurry = AnalysisResponse(
            warnings = listOf("blurry_image"),
            abstained = true,
            abstentionReason = "image_quality",
            verdictStatus = "abstained",
        )
        val rejected = LiveLeafRow(9, blurry, false, resultBox)
        content.plant(binding, combineLiveVerdict(listOf(accepted, rejected)))
        assertThat(binding.plantStatus.finding.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_disease_count, "Leaf spot", 1, 2))
        assertThat(binding.plantStatus.summary.text.toString())
            .contains(context.getString(R.string.live_scan_one_unresolved))
        assertThat(binding.plan.visibility).isEqualTo(View.VISIBLE)
        assertThat(binding.plan.isCurePlan).isTrue()
        content.leaf(binding, accepted)
        assertThat(binding.guide.visibility).isEqualTo(View.VISIBLE)
        assertThat(binding.leafStatus.summary.text.toString()).contains("Frontier")
        assertThat(binding.leafStatus.summary.text.toString()).contains("90%")
        assertThat(binding.diagnosis.children.filterIsInstance<TextView>().joinToString { it.text })
            .contains("Treatment step")
        content.leaf(binding, rejected)
        assertThat(binding.guide.visibility).isEqualTo(View.GONE)
        assertThat(binding.leafStatus.finding.text.toString())
            .isEqualTo(context.getString(R.string.live_scan_could_not_judge))
        assertThat(binding.leafStatus.summary.text.toString())
            .contains(context.getString(R.string.warning_blurry_image_title))
        assertThat(binding.leafStatus.summary.text.toString()).doesNotContain("90%")
        assertThat(binding.diagnosis.children.filterIsInstance<TextView>().joinToString { it.text })
            .doesNotContain("Treatment step")
    }

    @Test
    fun statusIncludesAndThumbnailRowsBindIndependently() {
        val item = LiveResultRowBinding.inflate(inflater, binding.leaves, false)
        binding.leaves.addView(item.root)
        assertThat(item.thumbnail.id).isEqualTo(R.id.thumbnail)
        assertThat(binding.plantStatus.root.id).isEqualTo(R.id.plant_status)
        assertThat(binding.leafStatus.root.id).isEqualTo(R.id.leaf_status)
        val healthy = LiveLeafRow(1, liveAnswer("healthy"), true, resultBox)
        content.plant(binding, combineLiveVerdict(listOf(healthy)))
        assertThat(binding.plan.isCurePlan).isFalse()
        val missing = LiveLeafRow(2, null, false, resultBox)
        content.leaf(binding, missing)
        assertThat(binding.plantStatus.statusLabel.text.toString())
            .isEqualTo(context.getString(R.string.status_healthy))
        content.plant(binding, combineLiveVerdict(listOf(missing)))
        assertThat(binding.plan.visibility).isEqualTo(View.GONE)
    }
}
