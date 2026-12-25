package com.plantdiseases.app.ui.live

import android.content.Context
import android.graphics.Typeface
import android.text.format.DateUtils
import android.widget.TextView
import androidx.annotation.ColorRes
import androidx.core.view.doOnAttach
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
import com.plantdiseases.app.util.live.LiveProblem
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.ReviewStage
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
     * The verdict card while the photos are on their way or with the server, which has [answered] so
     * many of them. Their rows then take the place of the waiting photos.
     */
    fun checking(page: LiveResultPageBinding, stage: ReviewStage, photos: Int, answered: Int = 0) {
        val card = page.status
        val counted = answered > 0
        val sending = !counted && (stage == ReviewStage.WAITING || stage == ReviewStage.SENDING)
        ResultLook.INCONCLUSIVE.apply(card.root, card.statusLabel, card.statusIcon)
        card.statusLabel.setText(R.string.live_scan_checking_label)
        card.statusIcon.setImageResource(R.drawable.ic_live_scan)
        card.finding.text = if (counted) {
            context.getString(R.string.live_scan_progress_leaves, answered, photos)
        } else {
            context.resources.getQuantityString(
                if (sending) R.plurals.live_scan_sending_photos else R.plurals.live_scan_checking_photos,
                photos,
                photos,
            )
        }
        card.appearance.isVisible = false
        card.summary.setText(
            when {
                sending -> R.string.live_scan_sending_next
                stage == ReviewStage.CHECKING_LONG -> R.string.live_scan_checking_long
                else -> R.string.live_scan_checking_time
            },
        )
        card.summary.isVisible = true
        measure(card, null)
        // The upload and the answered leaves are measured. Before the first answer nothing is.
        card.measureBar.isVisible = sending || counted
        if (counted) card.measureBar.progress = answered * 100 / photos
        card.checkProgress.isVisible = !sending && !counted
        card.healthyRow.isVisible = false
        card.facts.isVisible = false
        notice(card, null, null)
        page.waitingCard.isVisible = !counted
        page.leavesCard.isVisible = counted
        page.waitingShimmer.doOnAttach { page.waitingShimmer.showShimmer(true) }
        page.skeleton.isVisible = false
        page.symptomChecker.isVisible = false
        page.speciesNoteCard.isVisible = false
    }

    /**
     * The verdict card when the check did not end with a result. The photos stay in view while they
     * can still be sent, and the leaves the server did answer keep their rows.
     */
    fun failed(page: LiveResultPageBinding, problem: LiveProblem, title: String, body: String) {
        val card = page.status
        settle(page, ResultLook.INCONCLUSIVE)
        card.finding.text = title
        measure(card, null)
        notice(card, null, null)
        card.healthyRow.isVisible = false
        card.summary.text = body
        card.summary.isVisible = true
        page.waitingCard.isVisible = problem.canResend && !page.leavesCard.isVisible
        page.waitingShimmer.hideShimmer()
        page.symptomChecker.isVisible = !problem.canResend
    }

    fun problemTitle(problem: LiveProblem): String = context.getString(
        when (problem) {
            LiveProblem.NO_PHOTOS -> R.string.live_scan_no_photos_title
            LiveProblem.NOT_SENT -> R.string.live_scan_not_sent_title
            LiveProblem.BUSY -> R.string.live_scan_busy_title
            LiveProblem.LIMIT, LiveProblem.NETWORK_LIMIT -> R.string.live_scan_network_limit_title
            LiveProblem.ALREADY_USED -> R.string.live_scan_already_used_title
            LiveProblem.NO_ANSWER -> R.string.live_scan_no_answer_title
            LiveProblem.FAILED -> R.string.live_scan_check_failed_title
        },
    )

    fun problemBody(problem: LiveProblem): String = context.getString(
        when (problem) {
            LiveProblem.NO_PHOTOS -> R.string.live_scan_no_selection
            LiveProblem.NOT_SENT -> R.string.live_scan_not_sent
            LiveProblem.BUSY -> R.string.live_scan_busy
            LiveProblem.LIMIT, LiveProblem.NETWORK_LIMIT -> R.string.live_scan_network_limit
            LiveProblem.ALREADY_USED -> R.string.live_scan_already_used
            LiveProblem.NO_ANSWER -> R.string.live_scan_no_answer
            LiveProblem.FAILED -> R.string.live_scan_check_failed
        },
    )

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
        card.finding.text = when {
            main == null -> context.getString(R.string.live_scan_result_uncertain)
            !main.isHealthy -> name(main)
            result.checked == 1 -> context.getString(R.string.live_scan_one_healthy)
            result.healthy == result.checked -> context.getString(R.string.live_scan_all_healthy)
            else -> context.getString(R.string.live_scan_judged_healthy)
        }
        if (main != null && result.checked == 1) {
            // One leaf is a photo scan of that leaf, so its confidence says more than "1 of 1".
            confidence(card, main)
        } else {
            // A share of leaves takes the place of a confidence: no percentage exists for the whole plant.
            val (label, count) = when {
                main == null -> R.string.live_scan_row_judged to result.accepted
                main.isHealthy -> R.string.live_scan_row_healthy to result.healthy
                else -> R.string.live_scan_row_affected to result.diseases.first().count
            }
            measure(card, label, share(count, result), count, result.checked)
        }
        card.healthyRow.isVisible = main?.isHealthy == false && result.healthy > 0
        card.healthyValue.text = share(result.healthy, result)
        val unresolved = result.unresolved.takeIf { it > 0 }?.let { unresolvedLeaves(context, it) }
        val likely = if (result.uncertain) context.getString(R.string.live_scan_likely) else null
        val title = listOfNotNull(likely, unresolved).joinToString("\n").ifEmpty { null }
        notice(card, title, context.getString(R.string.live_scan_retake_plant))
        page.diseasesCard.isVisible = result.diseases.isNotEmpty()
        page.diseasesTitle.setText(
            if (result.diseases.any { it.certain }) R.string.live_scan_diseases_found else R.string.live_scan_possible_problems,
        )
        page.leavesCard.isVisible = result.checked > 0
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
        val now = comparison.now
        val before = comparison.before
        val date = DateUtils.formatDateTime(
            context,
            comparison.beforeTimestamp,
            DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH,
        )
        val counts = if (now.unclear == 0) {
            context.getString(R.string.live_scan_compare, now.affected, now.clear, date, before.affected, before.clear)
        } else {
            context.getString(
                R.string.live_scan_compare_unclear,
                now.affected,
                now.clear,
                now.unclear,
                date,
                before.affected,
                before.clear,
            )
        }
        return counts + "\n" + context.getString(R.string.live_scan_compare_note)
    }

    private fun share(count: Int, result: CombinedLiveVerdict) =
        context.getString(R.string.live_scan_count_of, count, result.checked)

    private fun confidence(card: LiveResultStatusBinding, answer: AnalysisResponse) {
        val percent = (answer.confidence * 100).toInt()
        measure(card, R.string.confidence_label, context.getString(R.string.confidence_format, percent), percent, 100)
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
        settle(page, look)
        card.finding.text = name(answer)
        if (row.waiting) {
            card.statusLabel.setText(R.string.live_scan_checking_label)
            card.statusIcon.setImageResource(R.drawable.ic_live_scan)
            card.finding.text = context.resources.getQuantityString(R.plurals.live_scan_checking_photos, 1, 1)
            card.checkProgress.isVisible = true
        }
        if (answer == null) measure(card, null) else confidence(card, answer)
        val basis = listOfNotNull(model(row)?.let { context.getString(R.string.live_scan_model, it) }, views(row))
        card.summary.isVisible = basis.isNotEmpty()
        card.summary.text = basis.joinToString("\n")
        // As on the regular page, a rejected photo explains itself in the description card.
        val rejected = answer == null && row.abstention != null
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
        val share = leafShare(context, disease.count, checked)
        // In the precision of a single answer, or a leaf with 90% reads 89% here.
        val percent = (disease.meanConfidence.toFloat() * 100).toInt()
        // One leaf has no average.
        val detail = if (disease.count == 1) {
            context.getString(R.string.live_scan_leaf_confidence, percent, share)
        } else {
            context.getString(R.string.live_scan_finding_detail, share, percent)
        }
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
    fun shareText(data: LiveResultData, species: LiveSpecies?): String {
        val result = data.combined
        val main = result.main ?: return unclearText(data, species)
        val treatment = treatment(main)
        return buildString {
            append(context.getString(R.string.share_diagnosis_header)).append("\n\n")
            speciesName(species)?.let { append(it).append("\n") }
            if (main.isHealthy) {
                append(name(main)).append(", ").append(leafShare(context, result.healthy, result.checked))
            } else {
                append(
                    result.diseases.joinToString("\n") { disease ->
                        val answer = data.rows.first { it.id == disease.bestLeafId }.answer
                        val line = "${name(answer)}, ${leafShare(context, disease.count, result.checked)}"
                        if (disease.certain) line else context.getString(R.string.live_scan_not_certain, line)
                    },
                )
            }
            if (result.uncertain) append("\n").append(context.getString(R.string.live_scan_likely))
            append("\n\n").append(description(main))
            if (treatment.isNotEmpty()) {
                append("\n\n").append(context.getString(R.string.share_treatment_label)).append("\n")
                append(numbered(treatment))
            }
        }
    }

    /** The plant's name in the page's language, when the species was found. */
    fun speciesName(species: LiveSpecies?): String? =
        localizedSpeciesName(species?.scientific, species?.common, russian)

    private fun unclearText(data: LiveResultData, species: LiveSpecies?) = buildString {
        append(context.getString(R.string.share_diagnosis_header)).append("\n\n")
        speciesName(species)?.let { append(it).append("\n") }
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
        card.healthyRow.isVisible = false
        card.facts.isVisible = false
        card.appearance.isVisible = look != ResultLook.INCONCLUSIVE && look != ResultLook.NOT_A_PLANT
        page.skeleton.isVisible = false
        page.waitingCard.isVisible = false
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
        text(page.treatmentCard, page.treatment, numbered(answer?.let(::treatment).orEmpty()))
        text(page.preventionCard, page.prevention, numbered(prevention))
    }

    private fun treatment(answer: AnalysisResponse) =
        if (russian) answer.treatmentRu.ifEmpty { answer.treatment } else answer.treatment

    private fun numbered(steps: List<String>) =
        steps.withIndex().joinToString("\n") { (index, step) -> "${index + 1}. $step" }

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
        val reason = when (row.abstention) {
            AnalysisAbstentionReasons.IMAGE_QUALITY -> R.string.warning_blurry_image_title
            AnalysisAbstentionReasons.OOD -> R.string.warning_nap_ood_gated_title
            AnalysisAbstentionReasons.NOT_A_PLANT -> R.string.status_not_a_plant
            else -> when (row.reason) {
                null -> null
                UnresolvedReason.MISSING -> R.string.live_scan_unknown_reason
                UnresolvedReason.LOW_CONFIDENCE -> R.string.warning_low_confidence_title
                UnresolvedReason.AMBIGUOUS -> R.string.live_scan_ambiguous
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

    /** How many photos of the leaf the answer rests on, and how many of them say the same by themselves. */
    private fun views(row: LiveLeafRow): String? {
        val views = row.views ?: return null
        val agree = views.agree?.takeIf { row.answer != null }
            ?: return context.getString(R.string.live_scan_views, views.judged)
        return context.getString(R.string.live_scan_views_agree, views.judged, agree)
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

/** "Could not judge 2 leaves.", on the result page and on the gallery card. */
internal fun unresolvedLeaves(context: Context, count: Int): String =
    context.resources.getQuantityString(R.plurals.live_scan_unresolved, count, count)

/** "3 of 8 leaves", on the result page, in shared text and on the gallery card. */
internal fun leafShare(context: Context, count: Int, checked: Int): String =
    context.resources.getQuantityString(R.plurals.live_scan_leaf_share, checked, count, checked)

/** The verdict of a saved scan in a list. An uncertain one never reads as a fact. */
internal fun LiveScanCard.title(context: Context): String {
    val key = classKey ?: return context.getString(R.string.status_inconclusive)
    if (!hasDisease) {
        return context.getString(if (uncertain) R.string.status_uncertain_healthy else R.string.status_healthy)
    }
    val russian = LocaleHelper.isRussian(context)
    val name = (if (russian) diseaseNameRu else diseaseName)
        .ifBlank { DiseaseLabels.displayName(key, russian) ?: key }
    return if (uncertain) context.getString(R.string.live_scan_not_certain, name) else name
}

/** How many leaves the verdict of a saved scan rests on. */
internal fun LiveScanCard.share(context: Context): String = when {
    hasDisease -> leafShare(context, affected, checked)
    classKey != null -> leafShare(context, healthy, checked)
    else -> unresolvedLeaves(context, unresolved)
}

/** Only a certain verdict is red or green. */
@ColorRes
internal fun LiveScanCard.ink(): Int = when {
    classKey == null -> R.color.neutral_blue
    uncertain -> R.color.warning_amber
    hasDisease -> R.color.disease_red
    else -> R.color.healthy_green
}
