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
        get() = azimuthDegrees.isFinite() && elevationDegrees.isFinite() && distanceMeters.isFinite() && distanceMeters > 0f

    /** Azimuth alone jumps when the camera is almost above the leaf, so compare whole view directions. */
    internal fun distinctFrom(other: LeafPose): Boolean {
        val distanceChange = abs(distanceMeters - other.distanceMeters) / other.distanceMeters
        if (distanceChange >= LiveTuning.VIEW_DISTANCE) return true
        val turn = Math.toRadians((azimuthDegrees - other.azimuthDegrees).toDouble())
        val here = Math.toRadians(elevationDegrees.toDouble())
        val there = Math.toRadians(other.elevationDegrees.toDouble())
        val cosine = sin(here) * sin(there) + cos(here) * cos(there) * cos(turn)
        return Math.toDegrees(acos(cosine.coerceIn(-1.0, 1.0))) >= LiveTuning.VIEW_DEGREES - ROUNDING_DEGREES
    }

    private companion object {
        const val ROUNDING_DEGREES = 1e-3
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
 * A ledger belongs to exactly one track. The caller retains the leaf photos taken at
 * bestTimestampMs and at [alternateMs], not one for every vote. The mean is for guidance only.
 * [temperature] is the fitted correction for votes of one leaf that are not really independent.
 */
class EvidenceLedger(private val temperature: Float = 1f) {
    private class View(
        val quality: Quality,
        val probabilities: Map<String, Float>,
        val embeddingHash: Long?,
        val pose: LeafPose?,
        /** The frame shows the whole leaf. */
        val complete: Boolean,
        zoom: Float,
    ) {
        /** Size in unzoomed pixels: a zoom step alone is not a new vantage point. */
        val scale = quality.cropShortSidePx / zoom

        fun distinctFrom(other: View): Boolean {
            if (pose != null && other.pose != null && pose.leafRelative == other.pose.leafRelative) {
                return pose.distinctFrom(other.pose)
            }
            // In 2D require *both* a change of appearance and a change of scale. A cut at the frame
            // edge changes both from the same spot, so only whole leaves can be compared.
            // No embedding means no claim that this is a new vantage point.
            if (!complete || !other.complete || embeddingHash == null || other.embeddingHash == null) return false
            val hamming = (embeddingHash xor other.embeddingHash).countOneBits()
            return hamming >= 10 && abs(scale / other.scale - 1f) >= 0.15f
        }
    }

    private class Photo(
        val timestampMs: Long,
        val view: View,
        val rank: Float,
        val capture: Boolean,
    ) {
        /** A whole leaf beats a clipped one, whatever their size and sharpness. A tap wins a tie. */
        fun beats(other: Photo?): Boolean = when {
            other == null -> true
            view.complete != other.view.complete -> view.complete
            else -> rank > other.rank || (capture && rank == other.rank)
        }
    }

    private val views = mutableListOf<View>()
    private var best: Photo? = null
    private var alternate: Photo? = null
    private var lastTimestamp = -1L
    internal var lastAcceptedMs = -1L
        private set
    internal var firstAcceptedMs = -1L
        private set

    /** How much the camera has zoomed in since the pass began. */
    internal var zoom = 1f

    /** Accepted observations, independent or not. They settle a leaf but never colour it. */
    internal var looks = 0
        private set
    var verdict: LeafVerdict = LeafVerdict()
        private set

    /** The best photo from a view independent of the best photo's view. */
    internal val alternateMs get() = alternate?.timestampMs
    internal val hasCompletePhoto get() = best?.view?.complete == true

    /** A later usable frame can compete again once the bounded queue evicts this photo. */
    internal fun evicted(timestampMs: Long) {
        if (verdict.serverConfirmed || verdict.bestTimestampMs != timestampMs) return
        best = null
        alternate = null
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
        if (pose?.valid == false) return verdict
        lastAcceptedMs = timestampMs
        if (looks++ == 0) firstAcceptedMs = timestampMs
        val view = View(quality, probabilities, embeddingHash, pose, complete, zoom)
        // A crop of an isolated leaf has no neighbours in it. Prefer such a
        // quality-approved photo, without changing its vote weight.
        val rank = quality.photoRank + if (isolated) 1f else 0f
        keep(Photo(timestampMs, view, rank, capture), canStorePhoto)
        if (photoOnly || views.size == MAX_VIEWS) return verdict
        if (views.any { !view.distinctFrom(it) }) {
            // The whole leaf takes the place of a piece that was seen first. A suspicion stays: the piece
            // may have been a closer look.
            if (!complete || verdict.flagged || views.singleOrNull()?.complete != false) return verdict
            views.clear()
        }
        views.add(view)

        val totalWeight = views.sumOf { it.quality.weight.toDouble() }
        val fused = probabilities.keys.associateWith { key ->
            val total = views.sumOf { it.probabilities.getValue(key).toDouble() * it.quality.weight }
            (total / totalWeight).toFloat()
        }
        val calibrated = softened(fused)
        verdict = LeafVerdict(stateFor(calibrated), views.size, calibrated, verdict.bestTimestampMs)
        return verdict
    }

    /** Do not give up an earlier photo when encoding the replacement fails. */
    private fun keep(photo: Photo, canStorePhoto: () -> Boolean) {
        val previous = best
        if (photo.beats(previous)) {
            if (!canStorePhoto()) return
            best = photo
            verdict = verdict.copy(bestTimestampMs = photo.timestampMs)
            alternate = listOfNotNull(alternate, previous)
                .filter { it.view.distinctFrom(photo.view) }
                .reduceOrNull { first, second -> if (second.beats(first)) second else first }
        } else if (previous != null && photo.beats(alternate) && photo.view.distinctFrom(previous.view)) {
            if (canStorePhoto()) alternate = photo
        }
    }

    private fun softened(fused: Map<String, Float>): Map<String, Float> {
        if (temperature == 1f) return fused
        val powered = fused.mapValues { (_, p) -> p.toDouble().pow(1.0 / temperature) }
        val total = powered.values.sum()
        return powered.mapValues { (_, p) -> (p / total).toFloat() }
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
