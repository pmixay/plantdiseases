package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Typeface
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.isVisible
import com.plantdiseases.app.R
import com.plantdiseases.app.data.GuideDataProvider
import com.plantdiseases.app.data.model.AnalysisAbstentionReasons
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.databinding.ActivityLiveResultBinding
import com.plantdiseases.app.databinding.LiveResultStatusBinding
import com.plantdiseases.app.ui.guide.GuideDetailActivity
import com.plantdiseases.app.util.DiseaseLabels
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.OfflineScanContent
import com.plantdiseases.app.util.live.CombinedLiveVerdict
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.UnresolvedReason

internal class LiveResultContent(private val context: Context) {
    private val russian = LocaleHelper.isRussian(context)

    fun name(answer: AnalysisResponse?): String {
        if (answer == null) return context.getString(R.string.live_scan_could_not_judge)
        if (answer.isHealthy) return context.getString(R.string.status_healthy)
        val label = if (russian) answer.diseaseNameRu else answer.diseaseName
        return label.ifBlank {
            DiseaseLabels.displayName(answer.classKey.orEmpty(), russian) ?: answer.diseaseName
        }
    }

    fun count(answer: AnalysisResponse, count: Int, checked: Int): String =
        if (checked == 1) {
            context.getString(R.string.live_scan_one_finding, name(answer))
        } else {
            context.getString(R.string.live_scan_disease_count, name(answer), count, checked)
        }

    fun plant(binding: ActivityLiveResultBinding, result: CombinedLiveVerdict) {
        val main = result.main
        val title = when {
            main == null -> context.getString(R.string.live_scan_result_uncertain)
            main.isHealthy -> context.getString(R.string.live_scan_healthy_sample, result.healthy, result.checked)
            else -> count(main, result.diseases.first().count, result.checked)
        }
        val unresolved = when (result.unresolved) {
            0 -> ""
            1 -> "\n" + context.getString(R.string.live_scan_one_unresolved)
            else -> "\n" + context.getString(R.string.live_scan_unresolved_count, result.unresolved)
        }
        val summary = context.getString(
            R.string.live_scan_summary,
            result.checked,
            result.accepted,
            result.healthy,
        ) + unresolved
        status(binding.plantStatus, main, title, summary)
        val key = main?.classKey
        binding.plan.isVisible = key != null
        if (key == null) return
        // The online plan would charge a second allowance and persist the result.
        binding.plan.isCurePlan = key != "healthy"
        binding.plan.bind(
            plan = OfflineScanContent.localCarePlan(key, russian),
            speciesDisplay = null,
            showApplyToReminders = false,
        )
        binding.plan.findViewById<TextView>(R.id.care_plan_subtitle).apply {
            setText(R.string.live_scan_basic_plan)
            typeface = Typeface.DEFAULT_BOLD
        }
    }

    private fun status(card: LiveResultStatusBinding, answer: AnalysisResponse?, title: String, summary: String) {
        val color: Int
        val background: Int
        val icon: Int
        val label: Int
        when {
            answer == null -> {
                color = R.color.neutral_blue
                background = R.color.neutral_blue_bg
                icon = R.drawable.ic_warning
                label = R.string.status_inconclusive
            }
            answer.isHealthy -> {
                color = R.color.healthy_green
                background = R.color.healthy_green_bg
                icon = R.drawable.ic_healthy
                label = R.string.status_healthy
            }
            else -> {
                color = R.color.disease_red
                background = R.color.disease_red_bg
                icon = R.drawable.ic_disease
                label = R.string.status_disease
            }
        }
        card.root.setCardBackgroundColor(context.getColor(background))
        card.statusLabel.setText(label)
        card.statusLabel.setTextColor(context.getColor(color))
        card.statusIcon.setImageResource(icon)
        if (answer == null) {
            card.statusIcon.setColorFilter(context.getColor(color))
        } else {
            card.statusIcon.clearColorFilter()
        }
        card.finding.text = title
        card.summary.text = summary
    }

    fun detail(row: LiveLeafRow, full: Boolean = false): String {
        val model = row.family?.replaceFirstChar { it.uppercase() }
        val confidence = row.confidence
        if (confidence != null) {
            return context.getString(R.string.live_scan_leaf_confidence, (confidence * 100).toInt(), model.orEmpty())
        }
        val reason = when (row.abstention) {
            AnalysisAbstentionReasons.IMAGE_QUALITY -> R.string.warning_blurry_image_title
            AnalysisAbstentionReasons.OOD -> R.string.warning_nap_ood_gated_title
            AnalysisAbstentionReasons.NOT_A_PLANT -> R.string.status_not_a_plant
            else -> when (row.reason) {
                UnresolvedReason.MISSING -> R.string.live_scan_unknown_reason
                UnresolvedReason.LOW_CONFIDENCE -> R.string.warning_low_confidence_title
                UnresolvedReason.AMBIGUOUS -> R.string.live_scan_ambiguous
                UnresolvedReason.UNCONFIRMED -> R.string.live_scan_unconfirmed
                UnresolvedReason.WARNING -> null
                else -> R.string.inconclusive_result_body
            }
        }
        val warnings = row.warnings.map { warning(it, full, row.showSuspected) }
        val notes = listOfNotNull(reason?.let { context.getString(it) }) + warnings
        val visible = if (full) notes.distinct() else notes.take(1)
        return (listOfNotNull(model) + visible).joinToString("\n")
    }

    private fun warning(value: String, full: Boolean, showSuspected: Boolean): String {
        if (full && showSuspected && value.startsWith("disease_suspected:")) {
            val name = DiseaseLabels.displayName(value.substringAfter(":"), russian)
            if (name != null) return context.getString(R.string.live_scan_suspected, name)
        }
        val label = when (value) {
            "blurry_image" -> if (full) R.string.warning_blurry_image else R.string.warning_blurry_image_title
            "nap_ood_gated" -> if (full) R.string.warning_nap_ood_gated else R.string.warning_nap_ood_gated_title
            "low_confidence" -> R.string.warning_low_confidence_title
            "very_low_confidence" -> R.string.warning_very_low_confidence_title
            "uncertain_healthy" -> R.string.warning_uncertain_healthy_title
            "viral_variegation_caveat" ->
                if (full) R.string.warning_viral_variegation else R.string.warning_viral_variegation_title
            else -> if (value.startsWith("disease_suspected:")) {
                R.string.warning_disease_suspected_title
            } else {
                R.string.live_scan_warning
            }
        }
        return context.getString(label)
    }

    fun leaf(binding: ActivityLiveResultBinding, row: LiveLeafRow) {
        val answer = row.answer
        status(binding.leafStatus, answer, name(answer), detail(row, full = true))
        val article = answer?.classKey?.let(GuideDataProvider::guideIdForDisease)
        binding.guide.isVisible = article != null
        binding.guide.setOnClickListener { article?.let { GuideDetailActivity.start(context, it) } }
        val body = binding.diagnosis
        body.removeAllViews()
        if (answer == null) {
            val advice = when (row.abstention) {
                AnalysisAbstentionReasons.NOT_A_PLANT -> R.string.not_a_plant_result_body
                else -> R.string.live_scan_retake
            }
            body.section(R.string.live_scan_try_again, context.getString(advice))
            return
        }
        val description = if (russian) answer.descriptionRu.ifBlank { answer.description } else answer.description
        val treatment = if (russian) answer.treatmentRu.ifEmpty { answer.treatment } else answer.treatment
        val prevention = if (russian) answer.preventionRu.ifEmpty { answer.prevention } else answer.prevention
        body.section(R.string.description_label, description)
        body.section(R.string.symptom_treatment_label, treatment.joinToString("\n") { "• $it" })
        body.section(R.string.symptom_prevention_label, prevention.joinToString("\n") { "• $it" })
        val candidates = answer.allProbs.orEmpty().entries.sortedByDescending { it.value }.take(3)
        body.section(
            R.string.alternatives_subtitle,
            candidates.joinToString("\n") { (key, score) ->
                val label = DiseaseLabels.displayName(key, russian) ?: key
                "$label  " + context.getString(R.string.confidence_format, (score * 100).toInt())
            },
        )
    }

    private fun LinearLayout.section(heading: Int, value: String) {
        if (value.isBlank()) return
        val gap = resources.getDimensionPixelSize(R.dimen.space_lg)
        addView(
            TextView(context).apply {
                setText(heading)
                setTextColor(context.getColor(R.color.on_surface))
                textSize = 16f
                typeface = Typeface.DEFAULT_BOLD
                setPadding(0, gap, 0, gap / 2)
            },
        )
        addView(
            TextView(context).apply {
                text = value
                textSize = 14f
                setTextColor(context.getColor(R.color.on_surface))
            },
        )
    }
}
