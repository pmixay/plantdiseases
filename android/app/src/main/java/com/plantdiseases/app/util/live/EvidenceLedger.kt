package com.plantdiseases.app.util.live

import kotlin.math.abs

/** One camera position relative to a leaf, when an AR pose is available. */
data class LeafPose(
    val azimuthDegrees: Float,
    val distanceMeters: Float,
    val leafRelative: Boolean = false,
    val cameraSector: Int? = null,
) {
    internal fun distinctFrom(other: LeafPose): Boolean {
        val angle = abs(azimuthDegrees % 360f - other.azimuthDegrees % 360f) % 360f
        val distanceChange = abs(distanceMeters - other.distanceMeters) / other.distanceMeters
        return minOf(angle, 360f - angle) >= 15f || distanceChange >= 0.25f
    }
}

/** Only an accepted server confirmation may turn a track red. */
enum class LeafState { SCANNING, SEEN, UNSURE, HEALTHY, DISEASED }

data class LeafVerdict(
    val state: LeafState = LeafState.SCANNING,
    val independentViews: Int = 0,
    val probabilities: Map<String, Float> = emptyMap(),
    val bestTimestampMs: Long? = null,
    val serverConfirmed: Boolean = false,
) {
    init {
        require(state != LeafState.DISEASED || serverConfirmed)
    }

    val flagged get() = state == LeafState.UNSURE || state == LeafState.DISEASED

    val finished: Boolean
        get() = serverConfirmed || state == LeafState.HEALTHY || independentViews >= EvidenceLedger.MAX_VIEWS
}

/**
 * A ledger belongs to exactly one track. The caller retains the whole frame referenced
 * by bestTimestampMs, not a crop or a frame for every vote. The mean is for guidance
 * only, pending independent track-level calibration on labelled scans.
 */
class EvidenceLedger {
    private data class View(
        val quality: Quality,
        val probabilities: Map<String, Float>,
        val embeddingHash: Long?,
        val pose: LeafPose?,
    ) {
        fun distinctFrom(other: View): Boolean {
            if (pose != null && other.pose != null && pose.leafRelative == other.pose.leafRelative) {
                return pose.distinctFrom(other.pose)
            }
            // In 2D require *both* a change of appearance and a change of scale.
            // No embedding means no claim that this is a new vantage point.
            if (embeddingHash == null || other.embeddingHash == null) return false
            val hamming = (embeddingHash xor other.embeddingHash).countOneBits()
            val relativeScale = quality.cropShortSidePx.toFloat() / other.quality.cropShortSidePx
            return hamming >= 10 && abs(relativeScale - 1f) >= 0.15f
        }
    }

    private val views = mutableListOf<View>()
    private var bestWeight = 0f
    private var bestComplete = false
    private var lastTimestamp = -1L
    internal var lastAcceptedMs = -1L
        private set
    var verdict: LeafVerdict = LeafVerdict()
        private set

    /** A later usable frame can compete again once the bounded queue evicts this photo. */
    internal fun evicted(timestampMs: Long) {
        if (verdict.serverConfirmed || verdict.bestTimestampMs != timestampMs) return
        bestWeight = 0f
        bestComplete = false
        verdict = verdict.copy(bestTimestampMs = null)
    }

    /**
     * Only for an accepted server verdict on this track's selected frame. Never call
     * for an error, rejection or abstention. Pass the submitted timestamp for async
     * callbacks so a late reply cannot confirm a different frame. Keep the local
     * probabilities intact for comparison with the server during the closed test.
     */
    fun confirmServer(diseased: Boolean, submittedTimestampMs: Long? = verdict.bestTimestampMs): LeafVerdict {
        if (verdict.serverConfirmed || submittedTimestampMs == null || submittedTimestampMs != verdict.bestTimestampMs) {
            return verdict
        }
        verdict = verdict.copy(
            state = if (diseased) LeafState.DISEASED else LeafState.HEALTHY,
            serverConfirmed = true,
        )
        return verdict
    }

    /**
     * Pass the model's original probability vector and rejection flag. Never convert
     * rejected logits, poor crops or an out-of-order callback into a healthy vote.
     */
    fun observe(
        timestampMs: Long,
        probabilities: Map<String, Float>,
        quality: Quality,
        abstained: Boolean,
        embeddingHash: Long? = null,
        pose: LeafPose? = null,
        isolated: Boolean = false,
        capture: Boolean = false,
        photoOnly: Boolean = false,
        complete: Boolean = true,
        canStorePhoto: () -> Boolean = { true },
    ): LeafVerdict {
        if (verdict.serverConfirmed || timestampMs <= lastTimestamp) return verdict
        lastTimestamp = timestampMs
        if (abstained || !quality.usable || !acceptable(probabilities)) return verdict
        if (pose != null && (!pose.azimuthDegrees.isFinite() || !pose.distanceMeters.isFinite() || pose.distanceMeters <= 0f)) {
            return verdict
        }
        lastAcceptedMs = timestampMs
        // Gamma can only confirm a single detected region. Prefer an isolated
        // quality-approved leaf for the photo, without changing its vote weight.
        val photoRank = quality.weight + if (isolated) 1f else 0f
        // Do not invalidate an earlier candidate when encoding the replacement fails.
        val preferCapture = capture && complete && (!bestComplete || photoRank == bestWeight)
        if ((preferCapture || photoRank > bestWeight) && canStorePhoto()) {
            bestWeight = photoRank
            bestComplete = complete
            verdict = verdict.copy(bestTimestampMs = timestampMs)
        }
        if (photoOnly || views.size == MAX_VIEWS) return verdict
        val view = View(quality, probabilities.toMap(), embeddingHash, pose)
        if (!views.all { view.distinctFrom(it) }) return verdict
        views.add(view)

        val totalWeight = views.sumOf { it.quality.weight.toDouble() }
        val fused = probabilities.keys.associateWith { key ->
            val total = views.sumOf { it.probabilities.getValue(key).toDouble() * it.quality.weight }
            (total / totalWeight).toFloat()
        }
        verdict = LeafVerdict(stateFor(fused), views.size, fused, verdict.bestTimestampMs)
        return verdict
    }

    private fun acceptable(probabilities: Map<String, Float>): Boolean {
        if (views.isNotEmpty() && probabilities.keys != verdict.probabilities.keys) return false
        if (probabilities.any { (key, p) -> key.isBlank() || p !in 0f..1f }) return false
        if (abs(probabilities.values.sum() - 1f) > 0.0001f) return false
        val rejected = probabilities["not_a_plant"] ?: 0f
        val unknown = probabilities["unknown"] ?: 0f
        return probabilities.values.max() > maxOf(rejected, unknown)
    }

    private fun stateFor(fused: Map<String, Float>): LeafState {
        val healthy = fused["healthy"] ?: 0f
        val alternative = fused.filterKeys { it != "healthy" }.values.maxOrNull() ?: 0f
        // Hysteresis applies to the outline, never to the model's winning class.
        // Leave green immediately on a concerning alternative or a conflicting view.
        val greenFloor = if (verdict.state == LeafState.HEALTHY) 0.80f else 0.90f
        val seenFloor = if (verdict.state == LeafState.UNSURE) 0.85f else 0.75f
        val consistent = views.all { (it.probabilities["healthy"] ?: 0f) > 0.5f }
        return when {
            !consistent || alternative >= 0.12f -> LeafState.UNSURE
            views.size >= 2 && healthy >= greenFloor -> LeafState.HEALTHY
            healthy < seenFloor || views.size == MAX_VIEWS -> LeafState.UNSURE
            else -> LeafState.SEEN
        }
    }

    companion object {
        const val MAX_VIEWS = 4
    }
}
