package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.effectiveAbstentionReason

/** Only a response accepted by the ledger can supply diagnosis content. */
internal class LiveLeafRow(
    val id: Int,
    response: AnalysisResponse?,
    confirmed: Boolean,
    box: Box,
) {
    val answer = response?.takeIf { confirmed && it.canConfirmLeaf(box) }
    val family = response?.family?.takeIf { it == "gamma" || it == "frontier" }
    val confidence = answer?.confidence
    val abstention = response?.effectiveAbstentionReason()
    val warnings = response?.warnings.orEmpty()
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

    val reason = when {
        answer != null -> null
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
)

internal data class CombinedLiveVerdict(
    val checked: Int,
    val healthy: Int,
    val unresolved: Int,
    val diseases: List<LiveFinding>,
    val main: AnalysisResponse?,
) {
    val accepted = checked - unresolved
}

/** One vote per submitted target. Exact ties retain submission order. */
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
                leaves.maxBy { requireNotNull(it.confidence) }.id,
            )
        }
        .sortedWith(
            compareByDescending<LiveFinding> { it.count }
                .thenByDescending { it.meanConfidence },
        )
    val leading = diseases.firstOrNull()
    val main = when {
        leading != null -> rows.first { it.id == leading.bestLeafId }.answer
        healthy.isNotEmpty() && healthy.size >= unresolved -> healthy.mapNotNull { it.answer }.maxBy { it.confidence }
        else -> null
    }
    return CombinedLiveVerdict(rows.size, healthy.size, unresolved, diseases, main)
}
