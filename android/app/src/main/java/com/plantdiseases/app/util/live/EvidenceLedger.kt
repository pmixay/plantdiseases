package com.plantdiseases.app.util.live

import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin

/** One camera position relative to a leaf, when an AR pose is available. */
data class LeafPose(
    val azimuthDegrees: Float,
    val distanceMeters: Float,
    val leafRelative: Boolean = false,
    val cameraSector: Int? = null,
    val elevationDegrees: Float = 0f,
) {
    internal val valid
        get() = azimuthDegrees.isFinite() &&
            elevationDegrees.isFinite() &&
            distanceMeters.isFinite() &&
            distanceMeters > 0f

    internal fun distinctFrom(other: LeafPose): Boolean {
        val distanceChange = abs(distanceMeters - other.distanceMeters) / other.distanceMeters
        return angleTo(other) >= 15f || distanceChange >= 0.25f
    }

    /** Between the two lines of sight. Above a leaf the azimuth alone jumps with every tremor of the hand. */
    internal fun angleTo(other: LeafPose): Float {
        val turn = Math.toRadians((azimuthDegrees - other.azimuthDegrees).toDouble())
        val here = Math.toRadians(elevationDegrees.toDouble())
        val there = Math.toRadians(other.elevationDegrees.toDouble())
        val cosine = sin(here) * sin(there) + cos(here) * cos(there) * cos(turn)
        return Math.toDegrees(acos(cosine.coerceIn(-1.0, 1.0))).toFloat()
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
}

/**
 * A ledger belongs to exactly one leaf. One good view is enough to send it, so the phone's own
 * votes only rank leaves. The caller keeps the leaf photo taken at bestTimestampMs, not one for
 * every vote. The mean is for ranking only. The views of one leaf are not really independent, and
 * [trackTemperature] is the server's correction for that: above 1 it softens the mean.
 */
class EvidenceLedger(private val trackTemperature: Float = 1f) {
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
    private var bestRank = 0f
    private var lastTimestamp = -1L
    var verdict: LeafVerdict = LeafVerdict()
        private set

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

    /** Whether the classifier gave a usable opinion on a crop. A refusal is never a healthy vote. */
    internal fun accepts(probabilities: Map<String, Float>, abstained: Boolean): Boolean =
        !abstained && acceptable(probabilities)

    /**
     * Pass the model's original probability vector and rejection flag. Never convert
     * rejected logits, poor crops or an out-of-order callback into a healthy vote.
     * [canStorePhoto] encodes the photo. When it fails, an earlier photo stays valid.
     */
    fun observe(
        timestampMs: Long,
        probabilities: Map<String, Float>,
        quality: Quality,
        abstained: Boolean,
        embeddingHash: Long? = null,
        pose: LeafPose? = null,
        canStorePhoto: () -> Boolean = { true },
    ): LeafVerdict {
        if (verdict.serverConfirmed || timestampMs <= lastTimestamp) return verdict
        lastTimestamp = timestampMs
        if (!quality.usable || !accepts(probabilities, abstained)) return verdict
        keepBetter(timestampMs, rank(quality, clear = true), canStorePhoto)
        if (views.size == MAX_VIEWS) return verdict
        val view = View(quality, probabilities.toMap(), embeddingHash, pose?.takeIf { it.valid })
        if (!views.all { view.distinctFrom(it) }) return verdict
        views.add(view)

        val totalWeight = views.sumOf { it.quality.weight.toDouble() }
        val fused = probabilities.keys.associateWith { key ->
            val total = views.sumOf { it.probabilities.getValue(key).toDouble() * it.quality.weight }
            (total / totalWeight).toFloat()
        }
        val judged = tempered(fused)
        verdict = LeafVerdict(stateFor(judged), views.size, judged, verdict.bestTimestampMs)
        return verdict
    }

    private fun tempered(fused: Map<String, Float>): Map<String, Float> {
        if (trackTemperature == 1f) return fused
        val powers = fused.mapValues { (_, p) -> p.toDouble().pow(1.0 / trackTemperature) }
        val total = powers.values.sum()
        return powers.mapValues { (_, p) -> (p / total).toFloat() }
    }

    /**
     * A good crop the classifier could not judge. Its photo may go to the server without a local
     * vote. A photo the classifier did judge always wins over it.
     */
    internal fun observeUnclear(timestampMs: Long, quality: Quality, canStorePhoto: () -> Boolean = { true }): LeafVerdict {
        if (verdict.serverConfirmed || timestampMs <= lastTimestamp) return verdict
        lastTimestamp = timestampMs
        if (quality.usable) keepBetter(timestampMs, rank(quality, clear = false), canStorePhoto)
        return verdict
    }

    /** A photo is encoded again only for a visible gain, not for every slightly sharper frame. */
    private fun keepBetter(timestampMs: Long, rank: Float, canStorePhoto: () -> Boolean) {
        val first = verdict.bestTimestampMs == null
        if ((first || rank >= bestRank + VISIBLE_GAIN) && canStorePhoto()) {
            bestRank = rank
            verdict = verdict.copy(bestTimestampMs = timestampMs)
        }
    }

    private fun acceptable(probabilities: Map<String, Float>): Boolean {
        if (probabilities.isEmpty()) return false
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
        // Hysteresis applies to the local rank, never to the model's winning class.
        // Leave healthy immediately on a concerning alternative or a conflicting view.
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
        private const val CLEAR = 1f
        private const val VISIBLE_GAIN = 0.1f
        private val NON_DISEASE = setOf("healthy", "not_a_plant", "unknown")

        /** How good a photo is. One the classifier could judge is always better than one it could not. */
        internal fun rank(quality: Quality, clear: Boolean): Float = quality.weight + if (clear) CLEAR else 0f

        /** The strongest disease class of one vote. Used to rank leaves, never shown. */
        internal fun risk(probabilities: Map<String, Float>): Float {
            var risk = 0f
            for ((key, value) in probabilities) if (key !in NON_DISEASE && value > risk) risk = value
            return risk
        }
    }
}
