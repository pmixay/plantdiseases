package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.effectiveAbstentionReason

/**
 * A response accepted by the ledger supplies a certain [answer]. A weak or ambiguous one about
 * the same leaf is still shown, marked uncertain, as on a photo scan.
 */
internal class LiveLeafRow(
    val id: Int,
    response: AnalysisResponse?,
    confirmed: Boolean,
    box: Box,
    /** 0 upper, 1 middle, 2 lower part of the plant. Null when unknown. */
    val band: Int? = null,
    /** The check still runs, so a missing answer may yet come. */
    pending: Boolean = false,
) {
    private val clear = response?.canConfirmLeaf(box) == true
    val certain = clear && confirmed
    val answer = response?.takeIf { certain || (!clear && it.describesLeaf(box)) }
    val family = response?.family?.takeIf { it == "gamma" || it == "frontier" }
    val confidence = answer?.confidence

    /** No answer from the server yet. */
    val waiting = pending && response == null
    val abstention = response?.effectiveAbstentionReason()
    val warnings = response?.warnings.orEmpty()

    /** What the answer rests on. Null when the server got one photo of the leaf. */
    val views = response?.views?.takeIf { it.judged > 1 }

    /** Classes the server could not rule out. */
    val possible = response?.predictionSet?.classes.orEmpty()
    val showSuspected = answer?.isHealthy == true
    val state = when {
        answer == null -> LeafState.UNSURE
        answer.isHealthy -> LeafState.HEALTHY
        else -> LeafState.DISEASED
    }

    /** The colour of the leaf: only a certain answer earns green or red. Null while there is no answer yet. */
    val outline = if (certain) state else LeafState.UNSURE.takeUnless { waiting }

    /** Why the leaf has no answer, or why its answer is uncertain. */
    val reason = when {
        certain || waiting -> null
        response == null || !response.available -> UnresolvedReason.MISSING
        abstention != null -> UnresolvedReason.ABSTAINED
        // The photo has a usable answer, but not for this leaf. Its warnings may be about a neighbour.
        answer == null && response.isAcceptedAnswer() -> UnresolvedReason.UNCONFIRMED
        warnings.isNotEmpty() -> UnresolvedReason.WARNING
        response.verdictStatus != "accepted" -> UnresolvedReason.REJECTED
        response.confidence < 0.75f -> UnresolvedReason.LOW_CONFIDENCE
        response.predictionSet?.classes?.size?.let { it > 1 } == true -> UnresolvedReason.AMBIGUOUS
        else -> UnresolvedReason.UNCONFIRMED
    }
}

internal enum class UnresolvedReason {
    MISSING,
    ABSTAINED,
    WARNING,
    REJECTED,
    LOW_CONFIDENCE,
    AMBIGUOUS,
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
    val main: AnalysisResponse?,
    /** [main] rests on weak or ambiguous answers only. */
    val uncertain: Boolean,
) {
    val accepted = checked - unresolved
}

private val strongest = compareBy<LiveLeafRow> { it.certain }.thenBy { it.confidence ?: 0f }

/**
 * One vote per submitted target. Exact ties retain submission order. A clear disease always
 * leads. An uncertain one leads only when healthy leaves do not outweigh the rest.
 */
internal fun combineLiveVerdict(rows: List<LiveLeafRow>): CombinedLiveVerdict {
    val healthy = rows.filter { it.state == LeafState.HEALTHY }
    val unresolved = rows.count { it.answer == null }
    val diseases = rows.filter { it.state == LeafState.DISEASED }
        .groupBy { requireNotNull(it.answer?.classKey) }
        .map { (key, leaves) ->
            LiveFinding(
                key,
                leaves.size,
                leaves.map { requireNotNull(it.confidence) }.average(),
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
    return CombinedLiveVerdict(
        checked = rows.size,
        healthy = healthy.size,
        unresolved = unresolved,
        diseases = diseases,
        main = main?.answer,
        uncertain = main?.certain == false,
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
