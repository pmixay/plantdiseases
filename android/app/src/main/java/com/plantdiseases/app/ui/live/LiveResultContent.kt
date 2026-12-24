package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Typeface
import android.text.format.DateUtils
import android.widget.TextView
import androidx.annotation.ColorRes
import androidx.core.view.isVisible
import com.google.android.material.card.MaterialCardView
import com.plantdiseases.app.R
import com.plantdiseases.app.data.local.LiveScanCard
import com.plantdiseases.app.data.model.AnalysisAbstentionReasons
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.databinding.LiveResultPageBinding
import com.plantdiseases.app.databinding.LiveResultStatusBinding
import com.plantdiseases.app.ui.result.ResultLook
import com.plantdiseases.app.ui.result.fillTo
import com.plantdiseases.app.ui.result.pipelineWarning
import com.plantdiseases.app.ui.result.showAlternatives
import com.plantdiseases.app.util.DiseaseLabels
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.OfflineScanContent
import com.plantdiseases.app.util.live.CombinedLiveVerdict
import com.plantdiseases.app.util.live.LiveComparison
import com.plantdiseases.app.util.live.LiveFinding
import com.plantdiseases.app.util.live.LiveLeafRow
import com.plantdiseases.app.util.live.LiveLeafShare
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.ResendState
import com.plantdiseases.app.util.live.UnresolvedReason
import com.plantdiseases.app.util.localizedSpeciesName

/** Binds the shared result page for the whole plant and for one leaf. */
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

    fun description(answer: AnalysisResponse): String =
        if (russian) answer.descriptionRu.ifBlank { answer.description } else answer.description

    /**
     * The verdict card while the server works on the photos: how many leaves are done, and no
     * verdict before the last one. A pass that waits in [resend] says what happens to its photos.
     */
    fun checking(page: LiveResultPageBinding, data: LiveResultData, resend: ResendState) {
        val card = page.status
        val waiting = resend != ResendState.NONE
        progress(page, context.getString(R.string.live_scan_checked_of, data.answered, data.rows.size), running = !waiting)
        if (waiting) card.statusLabel.setText(R.string.live_scan_paused)
        card.summary.isVisible = waiting
        card.summary.setText(
            if (resend == ResendState.WAITING_FOR_NETWORK) {
                R.string.live_scan_waiting_for_network
            } else {
                R.string.live_scan_resend_note
            },
        )
        action(page, R.string.live_scan_send_again.takeIf { waiting })
        page.symptomChecker.isVisible = false
    }

    /** The button of the verdict card, or none. */
    fun action(page: LiveResultPageBinding, label: Int?) {
        page.status.action.isVisible = label != null
        if (label != null) page.status.action.setText(label)
    }

    private fun progress(page: LiveResultPageBinding, message: String, running: Boolean = true) {
        val card = page.status
        settle(page, ResultLook.INCONCLUSIVE)
        card.statusLabel.setText(R.string.live_scan_checking_label)
        card.statusIcon.setImageResource(R.drawable.ic_live_scan)
        card.finding.text = message
        card.checkProgress.isVisible = running
        card.summary.isVisible = false
        measure(card, null)
        notice(card, null, null)
    }

    /** The verdict card when the check ended without a result: a failed upload, a used-up limit or no photo. */
    fun failed(page: LiveResultPageBinding, title: String, body: String) {
        val card = page.status
        settle(page, ResultLook.INCONCLUSIVE)
        card.finding.text = title
        measure(card, null)
        notice(card, null, null)
        card.summary.text = body
        card.summary.isVisible = true
        page.symptomChecker.isVisible = true
    }

    fun plant(page: LiveResultPageBinding, result: CombinedLiveVerdict) {
        val main = result.main
        val card = page.status
        val look = when {
            main == null -> ResultLook.INCONCLUSIVE
            main.isHealthy && result.uncertain -> ResultLook.UNCERTAIN_HEALTHY
            main.isHealthy -> ResultLook.HEALTHY
            result.uncertain -> ResultLook.UNCERTAIN_DISEASE
            else -> ResultLook.DISEASE
        }
        settle(page, look)
        card.finding.text = when (look) {
            ResultLook.HEALTHY, ResultLook.UNCERTAIN_HEALTHY -> context.getString(R.string.live_scan_judged_healthy)
            ResultLook.DISEASE, ResultLook.UNCERTAIN_DISEASE -> name(main)
            else -> context.getString(R.string.live_scan_result_uncertain)
        }
        // A share of leaves takes the place of a confidence: no percentage exists for the whole plant.
        val (label, count) = when (look) {
            ResultLook.HEALTHY, ResultLook.UNCERTAIN_HEALTHY -> R.string.live_scan_row_healthy to result.healthy
            ResultLook.DISEASE, ResultLook.UNCERTAIN_DISEASE ->
                R.string.live_scan_row_affected to result.diseases.first().count
            else -> R.string.live_scan_row_judged to result.accepted
        }
        measure(card, label, context.getString(R.string.live_scan_count_of, count, result.checked), count, result.checked)
        val unresolved = when (result.unresolved) {
            0 -> null
            1 -> context.getString(R.string.live_scan_one_unresolved)
            else -> context.getString(R.string.live_scan_unresolved_count, result.unresolved)
        }
        val likely = if (result.uncertain) context.getString(R.string.live_scan_likely) else null
        val title = listOfNotNull(likely, unresolved).joinToString("\n").ifEmpty { null }
        notice(card, title, context.getString(R.string.live_scan_retake))
        page.diseasesCard.isVisible = result.diseases.isNotEmpty()
        page.symptomChecker.isVisible = main == null
        plan(page, main)
        care(page, main)
    }

    /** Where the damage sits, and this scan beside the plant's scan before it. */
    fun facts(page: LiveResultPageBinding, data: LiveResultData, comparison: LiveComparison?) {
        val lines = listOfNotNull(band(data.band)?.let { context.getString(it) }, comparison?.let(::compare))
        page.status.facts.isVisible = lines.isNotEmpty()
        page.status.facts.text = lines.joinToString("\n")
    }

    private fun band(band: Int?): Int? = when (band) {
        0 -> R.string.live_scan_band_upper
        1 -> R.string.live_scan_band_middle
        2 -> R.string.live_scan_band_lower
        else -> null
    }

    private fun compare(comparison: LiveComparison): String {
        val date = DateUtils.formatDateTime(
            context,
            comparison.beforeTimestamp,
            DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH,
        )
        val counts = context.getString(
            R.string.live_scan_compared,
            affected(comparison.now),
            date,
            affected(comparison.before),
        )
        return counts + "\n" + context.getString(R.string.live_scan_compared_note)
    }

    private fun affected(share: LiveLeafShare): String {
        val count = context.getString(R.string.live_scan_count_of, share.affected, share.clear)
        if (share.unclear == 0) return count
        return context.getString(R.string.live_scan_count_unclear, count, share.unclear)
    }

    fun leaf(page: LiveResultPageBinding, row: LiveLeafRow) {
        val answer = row.answer
        val card = page.status
        val look = when {
            answer == null && row.abstention == AnalysisAbstentionReasons.NOT_A_PLANT -> ResultLook.NOT_A_PLANT
            answer == null -> ResultLook.INCONCLUSIVE
            answer.isHealthy && !row.certain -> ResultLook.UNCERTAIN_HEALTHY
            answer.isHealthy -> ResultLook.HEALTHY
            !row.certain -> ResultLook.UNCERTAIN_DISEASE
            else -> ResultLook.DISEASE
        }
        if (row.waiting) {
            progress(page, context.getString(R.string.live_scan_leaf_checking))
        } else {
            settle(page, look)
            card.finding.text = name(answer)
        }
        val percent = answer?.let { (it.confidence * 100).toInt() }
        if (percent == null) {
            measure(card, null)
        } else {
            measure(card, R.string.confidence_label, context.getString(R.string.confidence_format, percent), percent, 100)
        }
        val model = model(row)
        card.summary.isVisible = model != null
        card.summary.text = model?.let { context.getString(R.string.live_scan_model, it) }
        // As on the regular page, a rejected photo explains itself in the description card.
        val rejected = answer == null && row.abstention != null && !row.waiting
        // Without an answer the server's warnings may be about a neighbouring leaf.
        val warning = if (answer == null) null else warning(row)
        // The warning card already explains a shown answer that carries a server warning.
        val explained = rejected || warning != null
        notice(card, reason(row).takeUnless { explained }, advice(row))
        page.warningCard.isVisible = warning != null
        page.warningTitle.text = warning?.first
        page.warningBody.text = warning?.second
        text(page.descriptionCard, page.description, if (rejected) rejection(row.abstention) else "")
        page.symptomChecker.isVisible = answer == null && !row.waiting
        page.photoLabel.isVisible = look == ResultLook.DISEASE || look == ResultLook.UNCERTAIN_DISEASE
        plan(page, answer)
        care(page, answer)
        page.alternativesCard.isVisible = page.alternatives.showAlternatives(answer?.allProbs.orEmpty(), russian)
    }

    /** The shared species card, or one line while there is no match to show. */
    fun species(page: LiveResultPageBinding, species: LiveSpecies?, note: Int?) {
        val shown = page.speciesCard.bind(species?.scientific, species?.common)
        page.speciesNoteCard.isVisible = !shown && note != null
        if (note != null) page.speciesNote.setText(note)
    }

    fun finding(disease: LiveFinding, checked: Int): String {
        val detail = context.getString(
            R.string.live_scan_finding_detail,
            leafShare(context, disease.count, checked),
            (disease.meanConfidence * 100).toInt(),
        )
        return if (disease.certain) detail else context.getString(R.string.live_scan_not_certain, detail)
    }

    /** The first line of a leaf's row. */
    fun title(index: Int, row: LiveLeafRow): String {
        val name = if (row.waiting) context.getString(R.string.live_scan_checking_label) else name(row.answer)
        return context.getString(R.string.live_scan_leaf, index + 1, name)
    }

    /** The second line of a leaf's row: its confidence, and why it is uncertain or missing. */
    fun detail(row: LiveLeafRow): String {
        val model = model(row)
        val confidence = row.confidence
            ?: return listOfNotNull(model, reason(row)).joinToString(", ")
        val line = context.getString(R.string.live_scan_leaf_confidence, (confidence * 100).toInt(), model.orEmpty())
            .trimEnd(',', ' ')
        return listOfNotNull(line, reason(row)).joinToString("\n")
    }

    /**
     * The same text a photo scan shares, for the combined verdict. Diseases carry the same names
     * as on the page. Without a verdict it lists what was found out about each leaf.
     */
    fun shareText(data: LiveResultData): String {
        val result = data.combined
        val main = result.main ?: return unclearText(data)
        val treatment = treatment(main)
        return buildString {
            append(context.getString(R.string.share_diagnosis_header)).append("\n\n")
            speciesName(data)?.let { append(it).append("\n") }
            if (main.isHealthy) {
                append(name(main)).append(", ").append(leafShare(context, result.healthy, result.checked))
            } else {
                append(
                    result.diseases.joinToString("\n") { disease ->
                        val answer = data.rows.first { it.id == disease.bestLeafId }.vote
                        val line = "${name(answer)}, ${leafShare(context, disease.count, result.checked)}"
                        if (disease.certain) line else context.getString(R.string.live_scan_not_certain, line)
                    },
                )
            }
            if (result.uncertain) append("\n").append(context.getString(R.string.live_scan_likely))
            append("\n\n").append(description(main))
            if (treatment.isNotEmpty()) {
                append("\n\n").append(context.getString(R.string.share_treatment_label)).append("\n")
                append(treatment.withIndex().joinToString("\n") { "${it.index + 1}. ${it.value}" })
            }
        }
    }

    /** The plant's name in the page's language, when the species was found. */
    fun speciesName(data: LiveResultData): String? =
        localizedSpeciesName(data.species?.scientific, data.species?.common, russian)

    private fun unclearText(data: LiveResultData) = buildString {
        append(context.getString(R.string.share_diagnosis_header)).append("\n\n")
        speciesName(data)?.let { append(it).append("\n") }
        append(context.getString(R.string.live_scan_result_uncertain))
        data.rows.forEachIndexed { index, row ->
            append("\n").append(title(index, row))
            detail(row).takeIf { it.isNotBlank() }?.let { append(": ").append(it.replace("\n", ". ")) }
        }
    }

    private fun settle(page: LiveResultPageBinding, look: ResultLook) {
        val card = page.status
        look.apply(card.root, card.statusLabel, card.statusIcon)
        card.checkProgress.isVisible = false
        card.facts.isVisible = false
        card.action.isVisible = false
        card.appearance.isVisible = look != ResultLook.INCONCLUSIVE && look != ResultLook.NOT_A_PLANT
        page.skeleton.isVisible = false
    }

    private fun measure(card: LiveResultStatusBinding, label: Int?, value: String = "", count: Int = 0, total: Int = 0) {
        card.measureRow.isVisible = label != null
        card.measureBar.isVisible = label != null
        card.measureValue.text = value
        if (label == null) return
        card.measureLabel.setText(label)
        card.measureBar.fillTo(if (total > 0) count * 100 / total else 0)
    }

    private fun notice(card: LiveResultStatusBinding, title: String?, body: String?) {
        card.notice.isVisible = title != null
        card.noticeTitle.text = title
        card.noticeBody.text = body
    }

    private fun plan(page: LiveResultPageBinding, answer: AnalysisResponse?) {
        val key = answer?.classKey
        page.plan.isVisible = key != null
        if (key == null) return
        // The online plan would charge a second allowance.
        page.plan.isCurePlan = key != "healthy"
        page.plan.bind(
            plan = OfflineScanContent.localCarePlan(key, russian),
            speciesDisplay = null,
            showApplyToReminders = false,
        )
        page.plan.findViewById<TextView>(R.id.care_plan_subtitle).apply {
            setText(R.string.live_scan_basic_plan)
            typeface = Typeface.DEFAULT_BOLD
        }
    }

    private fun care(page: LiveResultPageBinding, answer: AnalysisResponse?) {
        val prevention = answer?.let {
            if (russian) it.preventionRu.ifEmpty { it.prevention } else it.prevention
        }.orEmpty()
        text(page.treatmentCard, page.treatment, bullets(answer?.let(::treatment).orEmpty()))
        text(page.preventionCard, page.prevention, bullets(prevention))
    }

    private fun treatment(answer: AnalysisResponse) =
        if (russian) answer.treatmentRu.ifEmpty { answer.treatment } else answer.treatment

    private fun bullets(steps: List<String>) = steps.joinToString("\n") { "• $it" }

    private fun text(card: MaterialCardView, view: TextView, value: String) {
        card.isVisible = value.isNotBlank()
        view.text = value
    }

    private fun model(row: LiveLeafRow) = row.family?.replaceFirstChar { it.uppercase() }

    /** What to do about an unclear leaf. Names the diagnoses that remain possible. */
    private fun advice(row: LiveLeafRow): String {
        val retake = context.getString(R.string.live_scan_retake)
        val possible = row.possible.takeIf { row.answer != null && it.size > 1 } ?: return retake
        val names = possible.joinToString(", ") { key ->
            if (key == "healthy") context.getString(R.string.status_healthy) else DiseaseLabels.displayName(key, russian) ?: key
        }
        return context.getString(R.string.live_scan_possible, names) + "\n" + retake
    }

    private fun reason(row: LiveLeafRow): String? {
        if (row.waiting) return null
        val reason = when (row.abstention) {
            AnalysisAbstentionReasons.IMAGE_QUALITY -> R.string.warning_blurry_image_title
            AnalysisAbstentionReasons.OOD -> R.string.warning_nap_ood_gated_title
            AnalysisAbstentionReasons.NOT_A_PLANT -> R.string.status_not_a_plant
            else -> when (row.reason) {
                null -> null
                UnresolvedReason.MISSING -> R.string.live_scan_unknown_reason
                UnresolvedReason.LOW_CONFIDENCE -> R.string.warning_low_confidence_title
                UnresolvedReason.AMBIGUOUS -> R.string.live_scan_ambiguous
                UnresolvedReason.DISAGREE -> R.string.live_scan_disagree
                UnresolvedReason.UNCONFIRMED -> R.string.live_scan_unconfirmed
                UnresolvedReason.WARNING -> when {
                    "very_low_confidence" in row.warnings -> R.string.warning_very_low_confidence_title
                    "low_confidence" in row.warnings -> R.string.warning_low_confidence_title
                    else -> R.string.live_scan_warning
                }
                UnresolvedReason.ABSTAINED, UnresolvedReason.REJECTED -> R.string.inconclusive_diagnosis_name
            }
        }
        return reason?.let { context.getString(it) }
    }

    /** A suspected class is named only behind an otherwise accepted healthy answer. */
    private fun warning(row: LiveLeafRow): Pair<String, String>? {
        val shown = row.warnings.filter { row.showSuspected || !it.startsWith("disease_suspected:") }
        return pipelineWarning(context, shown, russian)
    }

    private fun rejection(abstention: String?): String = context.getString(
        when (abstention) {
            AnalysisAbstentionReasons.IMAGE_QUALITY -> R.string.warning_blurry_image
            AnalysisAbstentionReasons.OOD -> R.string.warning_nap_ood_gated
            AnalysisAbstentionReasons.NOT_A_PLANT -> R.string.not_a_plant_result_body
            else -> R.string.inconclusive_result_body
        },
    )
}

/** The verdict of a saved scan in a list. An uncertain one never reads as a fact. */
internal fun LiveScanCard.title(context: Context): String {
    val key = classKey ?: return context.getString(R.string.status_inconclusive)
    if (!isDiseased) {
        return context.getString(if (isHealthy) R.string.status_healthy else R.string.status_uncertain_healthy)
    }
    val russian = LocaleHelper.isRussian(context)
    val name = (if (russian) diseaseNameRu else diseaseName)
        .ifBlank { DiseaseLabels.displayName(key, russian) ?: key }
    return if (uncertain) context.getString(R.string.live_scan_not_certain, name) else name
}

/** How many leaves the verdict of a saved scan rests on. */
internal fun LiveScanCard.share(context: Context): String = when {
    isDiseased -> leafShare(context, affected, checked)
    classKey != null -> leafShare(context, healthy, checked)
    unresolved == 1 -> context.getString(R.string.live_scan_one_unresolved)
    else -> context.getString(R.string.live_scan_unresolved_count, unresolved)
}

/** Only a certain verdict is red or green. */
@ColorRes
internal fun LiveScanCard.ink(): Int = when {
    classKey == null -> R.color.neutral_blue
    uncertain -> R.color.warning_amber
    isDiseased -> R.color.disease_red
    else -> R.color.healthy_green
}

/** "3 of 8 leaves", on the result page, in shared text and on the gallery card. */
internal fun leafShare(context: Context, count: Int, checked: Int): String =
    context.resources.getQuantityString(R.plurals.live_scan_leaf_share, checked, count, checked)
