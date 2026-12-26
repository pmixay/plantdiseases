package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.diagnosticContractViolation
import com.plantdiseases.app.data.model.isEffectivelyAbstained

/**
 * The server judges a whole photo: Gamma, or Frontier for the few photos Gamma
 * was least sure of. Either answer confirms under the same rules. A good
 * diagnosis for another leaf in the same picture must never confirm this track.
 * Use the target's upright box, normalized to the submitted photo.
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

/** A clear answer for this leaf: one class, no warning and enough confidence. */
internal fun AnalysisResponse.canConfirmLeaf(submitted: Box): Boolean =
    describesLeaf(submitted) &&
        confidence >= 0.75f &&
        warnings.isNullOrEmpty() &&
        (predictionSet == null || predictionSet.classes == listOf(classKey)) &&
        detection?.isDiseased == !isHealthy

/**
 * An accepted answer about this leaf, also when it is weak or has alternatives. The
 * result page shows it as uncertain, as a photo scan does. It never confirms a track.
 */
internal fun AnalysisResponse.describesLeaf(submitted: Box): Boolean =
    isAcceptedAnswer() && detection?.matches(submitted) == true

/** An accepted answer about the photo. Whether it is about the target leaf is a separate question. */
internal fun AnalysisResponse.isAcceptedAnswer(): Boolean =
    available &&
        family in CONFIRMING_FAMILIES &&
        requestedFamily == family &&
        familyFallbackReason == null &&
        verdictStatus == "accepted" &&
        !isEffectivelyAbstained() &&
        diagnosticContractViolation() == null &&
        isHealthy == (classKey == "healthy")

private val CONFIRMING_FAMILIES = setOf("gamma", "frontier")

/** Above this share of the photo, the target leaf is the photo's subject. A leaf crop has about 0.7. */
private const val LEAF_PHOTO_SHARE = 0.6f

private fun Detection.matches(submitted: Box): Boolean {
    if (!submitted.valid || imageWidth !in 1..1024 || imageHeight !in 1..1024) return false
    val leafPhoto = submitted.width * submitted.height >= LEAF_PHOTO_SHARE
    // The detector may find no separate leaf in a close crop. The server then judges the whole crop.
    val region = primaryRegion ?: return leafPhoto && regions.isEmpty()
    if (region !in regions) return false
    val width = imageWidth.toFloat()
    val height = imageHeight.toFloat()
    val detected = Box(
        region.x / width,
        region.y / height,
        (region.x.toFloat() + region.width) / width,
        (region.y.toFloat() + region.height) / height,
    )
    if (!detected.valid) return false
    // Edges of neighbours in a leaf crop have little area in the server's vote. The highlighted
    // region must still lie on the target.
    if (leafPhoto) return detected.shareInside(submitted) >= 0.5f
    // In a wide frame the server's vote covers every leaf, so only a lone region can be this leaf.
    return regions.size == 1 && detected.iou(submitted) >= 0.5f
}

private fun Box.shareInside(other: Box): Float {
    val overlapWidth = minOf(right, other.right) - maxOf(left, other.left)
    val overlapHeight = minOf(bottom, other.bottom) - maxOf(top, other.top)
    if (overlapWidth <= 0f || overlapHeight <= 0f) return 0f
    return overlapWidth * overlapHeight / (width * height)
}
