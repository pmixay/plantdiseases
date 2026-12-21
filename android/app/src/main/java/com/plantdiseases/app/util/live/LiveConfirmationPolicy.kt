package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.diagnosticContractViolation
import com.plantdiseases.app.data.model.isEffectivelyAbstained

/**
 * The server judges a whole frame: Gamma, or Frontier for the few frames Gamma
 * was least sure of. Either answer confirms under the same rules. A good
 * diagnosis for another leaf in the same picture must never confirm this track.
 * Use the submitted frame's upright, normalized box.
 */
fun EvidenceLedger.applyConfirmation(
    analysis: AnalysisResponse,
    submittedTimestampMs: Long,
    submittedBox: Box,
): Boolean {
    if (verdict.serverConfirmed || verdict.bestTimestampMs != submittedTimestampMs) return false
    if (!analysis.canConfirmLeaf(submittedBox)) return false
    return confirmServer(!analysis.isHealthy, submittedTimestampMs).serverConfirmed
}

internal fun AnalysisResponse.canConfirmLeaf(submitted: Box): Boolean =
    available &&
        family in CONFIRMING_FAMILIES &&
        requestedFamily == family &&
        familyFallbackReason == null &&
        verdictStatus == "accepted" &&
        !isEffectivelyAbstained() &&
        diagnosticContractViolation() == null &&
        confidence >= 0.75f &&
        warnings.isNullOrEmpty() &&
        (predictionSet == null || predictionSet.classes == listOf(classKey)) &&
        isHealthy == (classKey == "healthy") &&
        detection?.let { it.isDiseased == !isHealthy && it.matches(submitted) } == true

private val CONFIRMING_FAMILIES = setOf("gamma", "frontier")

private fun Detection.matches(submitted: Box): Boolean {
    val region = primaryRegion ?: return false
    // Gamma aggregates crop votes, then highlights the least healthy region.
    // Even a perfect overlap cannot attribute a multi-region vote to one leaf.
    if (regions.singleOrNull() != region) return false
    if (!submitted.valid || imageWidth !in 1..1024 || imageHeight !in 1..1024) return false
    val width = imageWidth.toFloat()
    val height = imageHeight.toFloat()
    val detected = Box(
        region.x / width,
        region.y / height,
        (region.x.toFloat() + region.width) / width,
        (region.y.toFloat() + region.height) / height,
    )
    return detected.valid && detected.iou(submitted) >= 0.5f
}
