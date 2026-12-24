package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveLeafView
import com.plantdiseases.app.data.model.effectiveAbstentionReason

/** What one photo of a leaf says about that leaf. */
private class LeafAnswer(val response: AnalysisResponse?, confirmed: Boolean, val box: Box) {
    private val clear = response?.canConfirmLeaf(box) == true
    val certain = clear && confirmed
    val answer = response?.takeIf { certain || (!clear && it.describesLeaf(box)) }
    val confidence = answer?.confidence ?: 0f
}

private val strongestAnswer = compareBy<LeafAnswer> { it.certain }.thenBy { it.confidence }

/**
 * A response accepted by the review supplies a certain [answer]. A weak or ambiguous one about
 * the same leaf is still shown, marked uncertain, as on a photo scan. A [second] photo may back
 * a clear answer. Two photos that name different classes leave the leaf uncertain, and two weak
 * answers never add up to a certain one.
 */
internal class LiveLeafRow(
    val id: Int,
    response: AnalysisResponse?,
    confirmed: Boolean,
    box: Box,
    second: LiveLeafView? = null,
    /** 0 upper, 1 middle, 2 lower part of the plant. Null when unknown. */
    val band: Int? = null,
    /** A photo of this leaf is still being checked. */
    pending: Boolean = false,
) {
    private val views = listOfNotNull(
        LeafAnswer(response, confirmed, box),
        second?.let { LeafAnswer(it.response, it.confirmed, it.box) },
    )
    private val answered = views.filter { it.answer != null }
    private val disagree = answered.map { it.answer?.classKey }.distinct().size > 1
    private val shown = when {
        disagree -> answered.maxBy { it.confidence }
        else -> answered.maxWithOrNull(strongestAnswer) ?: views.first()
    }

    /** The photo that [answer] and [box] belong to: 0 the leaf's own photo, 1 its second view. */
    val view = views.indexOf(shown)
    val box = shown.box
    val certain = shown.certain && !disagree
    val answer = shown.answer

    /** No photo of this leaf has a usable answer yet, and one is still on its way. */
    val waiting = pending && answer == null
    val family = shown.response?.family?.takeIf { it == "gamma" || it == "frontier" }
    val confidence = answer?.confidence
    val abstention = shown.response?.effectiveAbstentionReason()
    val warnings = shown.response?.warnings.orEmpty()

    /** Classes the server could not rule out. */
    val possible = (if (disagree) answered else listOf(shown))
        .flatMap { photo ->
            val classes = photo.response?.predictionSet?.classes.orEmpty()
            if (disagree) listOfNotNull(photo.answer?.classKey) + classes else classes
        }
        .distinct()
    val showSuspected = answer?.isHealthy == true

    /**
     * The answer that counts for the plant in [combineLiveVerdict], certain or not. It differs from
     * [answer] when the photos disagree and the more confident one is healthy: the other one names
     * a disease, and that must reach the plant's result.
     */
    val vote = answered.filter { disagree && it.answer?.isHealthy == false }.maxByOrNull { it.confidence }?.answer ?: answer

    /** The class of [vote]. */
    val state = when {
        vote == null -> LeafState.UNSURE
        vote.isHealthy -> LeafState.HEALTHY
        else -> LeafState.DISEASED
    }

    /** The colour of the leaf. Only a certain answer earns green or red. */
    val outline = if (certain) state else LeafState.UNSURE

    /** Why the leaf has no answer, or why its answer is uncertain. */
    val reason = when {
        certain || waiting -> null
        disagree -> UnresolvedReason.DISAGREE
        else -> shown.doubt()
    }
}

private fun LeafAnswer.doubt() = when {
    response == null || !response.available -> UnresolvedReason.MISSING
    response.effectiveAbstentionReason() != null -> UnresolvedReason.ABSTAINED
    // The photo has a usable answer, but not for this leaf. Its warnings may be about a neighbour.
    answer == null && response.isAcceptedAnswer() -> UnresolvedReason.UNCONFIRMED
    !response.warnings.isNullOrEmpty() -> UnresolvedReason.WARNING
    response.verdictStatus != "accepted" -> UnresolvedReason.REJECTED
    response.confidence < 0.75f -> UnresolvedReason.LOW_CONFIDENCE
    response.predictionSet?.classes?.size?.let { it > 1 } == true -> UnresolvedReason.AMBIGUOUS
    else -> UnresolvedReason.UNCONFIRMED
}

internal enum class UnresolvedReason {
    MISSING,
    ABSTAINED,
    WARNING,
    REJECTED,
    LOW_CONFIDENCE,
    AMBIGUOUS,

    /** Two photos of the leaf name different classes. */
    DISAGREE,
    UNCONFIRMED,
}

internal data class LiveFinding(
    val classKey: String,
    val count: Int,
    val meanConfidence: Double,
    val bestLeafId: Int,
    /** At least one leaf has a clear answer for this class. */
    val certain: Boolean,
)

internal data class CombinedLiveVerdict(
    val checked: Int,
    val healthy: Int,
    val unresolved: Int,
    val diseases: List<LiveFinding>,
    /** The [LiveLeafRow.vote] of the leading leaf. */
    val main: AnalysisResponse?,
    /** [main] rests on weak or ambiguous answers only, or says healthy although two photos of a leaf disagree. */
    val uncertain: Boolean,
) {
    val accepted = checked - unresolved
}

private val strongest = compareBy<LiveLeafRow> { it.certain }.thenBy { it.vote?.confidence ?: 0f }

/**
 * One vote per submitted target. Exact ties retain submission order. A clear disease always
 * leads. An uncertain one leads only when healthy leaves do not outweigh the rest. Two photos that
 * name different classes include a disease, so a plant with such a leaf is never healthy for certain.
 */
internal fun combineLiveVerdict(rows: List<LiveLeafRow>): CombinedLiveVerdict {
    val healthy = rows.filter { it.state == LeafState.HEALTHY }
    val unresolved = rows.count { it.answer == null }
    val diseases = rows.filter { it.state == LeafState.DISEASED }
        .groupBy { requireNotNull(it.vote?.classKey) }
        .map { (key, leaves) ->
            LiveFinding(
                key,
                leaves.size,
                leaves.map { requireNotNull(it.vote?.confidence) }.average(),
                leaves.maxWith(strongest).id,
                leaves.any { it.certain },
            )
        }
        .sortedWith(
            compareByDescending<LiveFinding> { it.certain }
                .thenByDescending { it.count }
                .thenByDescending { it.meanConfidence },
        )
    val leading = diseases.firstOrNull()
    val affected = diseases.sumOf { it.count }
    val mostlyHealthy = healthy.isNotEmpty() &&
        healthy.size >= rows.size - healthy.size &&
        (healthy.any { it.certain } || healthy.size > affected)
    val main = when {
        leading != null && (leading.certain || !mostlyHealthy) -> rows.first { it.id == leading.bestLeafId }
        mostlyHealthy -> healthy.maxWith(strongest)
        else -> null
    }
    val doubted = main?.state == LeafState.HEALTHY && rows.any { it.reason == UnresolvedReason.DISAGREE }
    return CombinedLiveVerdict(
        checked = rows.size,
        healthy = healthy.size,
        unresolved = unresolved,
        diseases = diseases,
        main = main?.vote,
        uncertain = main != null && (!main.certain || doubted),
    )
}

/** Fewer affected leaves than this say nothing about where the damage sits. */
private const val MIN_BAND_LEAVES = 3

/**
 * The part of the plant with at least three quarters of the affected leaves, or null. Healthy or
 * sick, some checked leaf must sit elsewhere: a scan of the lower leaves alone cannot say that
 * the damage is mostly there. Counts certain answers only.
 */
internal fun affectedBand(rows: List<LiveLeafRow>): Int? {
    val checked = rows.filter { it.certain }
    val affected = checked.filter { it.state == LeafState.DISEASED }
    if (affected.size < MIN_BAND_LEAVES) return null
    val (band, count) = affected.mapNotNull { it.band }.groupingBy { it }.eachCount().maxByOrNull { it.value }
        ?: return null
    val elsewhere = checked.any { it.band != null && it.band != band }
    return band.takeIf { elsewhere && count * 4 >= affected.size * 3 }
}
