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
) {
    private val clear = response?.canConfirmLeaf(box) == true
    val certain = clear && confirmed
    val answer = response?.takeIf { certain || (!clear && it.describesLeaf(box)) }
    val family = response?.family?.takeIf { it == "gamma" || it == "frontier" }
    val confidence = answer?.confidence
    val abstention = response?.effectiveAbstentionReason()
    val warnings = response?.warnings.orEmpty()

    /** Classes the server could not rule out. */
    val possible = response?.predictionSet?.classes.orEmpty()
    val showSuspected = response?.available == true &&
        response.verdictStatus == "accepted" &&
        response.isHealthy &&
        response.classKey == "healthy" &&
        abstention == null
    val state = when {
        answer == null -> LeafState.UNSURE
        answer.isHealthy -> LeafState.HEALTHY
        else -> LeafState.DISEASED
    }

    /** Why the leaf has no answer, or why its answer is uncertain. */
    val reason = when {
        certain -> null
        response == null || !response.available -> UnresolvedReason.MISSING
        abstention != null -> UnresolvedReason.ABSTAINED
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
