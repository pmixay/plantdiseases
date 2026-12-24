package com.plantdiseases.app.util.live

import kotlin.math.abs
import kotlin.math.roundToInt

/** Coordinates in the upright image, normalized to [0, 1] before the preview's crop. */
data class Box(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width get() = right - left
    val height get() = bottom - top
    internal val centerX get() = (left + right) / 2f
    internal val centerY get() = (top + bottom) / 2f

    internal fun shifted(dx: Float, dy: Float) = Box(left + dx, top + dy, right + dx, bottom + dy)

    /** The same region after the picture is enlarged around its centre. It may reach outside the frame. */
    internal fun enlarged(ratio: Float) = Box(
        0.5f + (left - 0.5f) * ratio,
        0.5f + (top - 0.5f) * ratio,
        0.5f + (right - 0.5f) * ratio,
        0.5f + (bottom - 0.5f) * ratio,
    )

    internal fun similarSize(other: Box): Boolean =
        width / other.width in 0.7f..1.43f && height / other.height in 0.7f..1.43f

    internal val valid: Boolean
        get() = left >= 0f && top >= 0f && right <= 1f && bottom <= 1f && width > 0f && height > 0f

    internal fun iou(other: Box): Float {
        val w = minOf(right, other.right) - maxOf(left, other.left)
        val h = minOf(bottom, other.bottom) - maxOf(top, other.top)
        if (w <= 0f || h <= 0f) return 0f
        val intersection = w * h
        return intersection / (width * height + other.width * other.height - intersection)
    }
}

data class LeafDetection(val box: Box, val score: Float)

data class LeafTrack(
    val id: Int,
    val box: Box,
    val score: Float,
    val lastSeenMs: Long,
    val world: ArWorldPoint? = null,
    /** Two readings in a row put the leaf at the same place in space. */
    val stableDepth: Boolean = false,
)

/** Vote for a common translation before requiring any overlap. Only adjacent observations vote. */
private class PanEstimate {
    private val votes = IntArray(SIDE * SIDE)
    private val source = IntArray(votes.size)
    private val destinations = LongArray(votes.size)
    private val dx = FloatArray(votes.size)
    private val dy = FloatArray(votes.size)

    fun estimate(previous: List<LeafTrack>, current: List<LeafDetection>, hadConsensus: Boolean): Pair<Float, Float>? {
        val count = minOf(previous.size, current.size)
        if (count < 2) return null
        votes.fill(0)
        source.fill(-1)
        destinations.fill(0L)
        for ((i, track) in previous.withIndex()) {
            val before = track.box
            for ((j, leaf) in current.withIndex()) {
                if (!before.similarSize(leaf.box)) continue
                val x = leaf.box.centerX - before.centerX
                val y = leaf.box.centerY - before.centerY
                val column = (x * SCALE).roundToInt() + SIDE / 2
                val row = (y * SCALE).roundToInt() + SIDE / 2
                if (column !in 0 until SIDE || row !in 0 until SIDE) continue
                val bin = row * SIDE + column
                // The merged list has at most 64 boxes. Count each end once per translation.
                val bit = 1L shl j
                if (source[bin] == i || (destinations[bin] and bit) != 0L) continue
                source[bin] = i
                destinations[bin] = destinations[bin] or bit
                if (votes[bin] == 0) {
                    dx[bin] = 0f
                    dy[bin] = 0f
                }
                votes[bin]++
                dx[bin] += x
                dy[bin] += y
            }
        }
        val best = votes.indices.maxBy { votes[it] }
        val support = votes[best]
        if (support < 2 || support * 5 < count) return null
        // Preserve opposing velocities at a crossing. After a common pan,
        // two stationary votes instead tell us that the camera stopped.
        if (support == 2 && best == votes.size / 2 && !hadConsensus) return null
        if (votes.indices.any { it != best && votes[it] == support }) return null
        return dx[best] / support to dy[best] / support
    }

    private companion object {
        const val SIDE = 17
        const val SCALE = 32
    }
}

/**
 * Session-local, single-threaded tracker. Only strong detections can start a track.
 * A weak detection can rescue an unmatched track but can never steal a strong match.
 * Tunable association scores are separate from the detector's own score and NMS gates.
 */
class LeafTracker(
    private val startScore: Float = START_SCORE,
    private val keepScore: Float = 0.15f,
    private val minimumIou: Float = 0.25f,
) {
    init {
        require(keepScore in 0f..startScore && startScore <= 1f)
        require(minimumIou > 0f && minimumIou <= 1f)
    }

    private data class Motion(
        val track: LeafTrack,
        val vx: Float = 0f,
        val vy: Float = 0f,
        var carried: Box? = null,
    ) {
        fun enlarged(ratio: Float) =
            Motion(track.copy(box = track.box.enlarged(ratio)), vx * ratio, vy * ratio, carried?.enlarged(ratio))

        fun predict(now: Long): Box {
            carried?.let { return it }
            // Extrapolate over a short dropout only. A single jittery frame should
            // not send a prediction across the whole screen during a long pause.
            val dt = (now - track.lastSeenMs).coerceAtMost(250L)
            val b = track.box
            return b.shifted(dt * vx, dt * vy)
        }

        fun matched(detection: LeafDetection, now: Long, point: ArWorldPoint?): Motion {
            val b = detection.box
            val old = track.box
            val dt = (now - track.lastSeenMs).toFloat()
            val dx = ((b.left + b.right) - (old.left + old.right)) / 2f
            val dy = ((b.top + b.bottom) - (old.top + old.bottom)) / 2f
            val stable = track.world != null && point != null && point.distanceTo(track.world) <= MAX_DRIFT_METERS
            val next = LeafTrack(track.id, b, detection.score, now, point, stable)
            // A rescan may be from a different camera pose. The jump across
            // the expired image window is not a velocity for the next frame.
            if (now - track.lastSeenMs >= IMAGE_TTL_MS) return Motion(next)
            return Motion(next, dx / dt, dy / dt)
        }
    }

    private data class Match(val id: Int, val index: Int, val iou: Float)

    private val tracks = mutableMapOf<Int, Motion>()
    private val strong = ArrayList<LeafDetection>()
    private val weak = ArrayList<LeafDetection>()
    private val unmatched = ArrayList<LeafTrack>()
    private val matches = ArrayList<Match>()
    private val spatial = ArrayList<Match>()
    private val recovery = ArrayList<Match>()
    private val pan = PanEstimate()
    private var hadConsensus = false
    private var previous = emptyList<LeafTrack>()
    private val ranked = compareByDescending<Match> { it.iou }
    private var positions = arrayOfNulls<ArWorldPoint>(LeafTiles.MAX_MERGED)
    private var used = BooleanArray(positions.size)
    private var nextId = 1
    private var lastTimestamp = -1L

    /** Tracks still alive, a live view. A stable 3D location is kept for a short rescan. Discard ledgers after expiry. */
    val activeIds: Set<Int> get() = tracks.keys

    /** The camera zoomed by [ratio] around the centre, so every known box grew or shrank with the picture. */
    fun rescale(ratio: Float) {
        if (!ratio.isFinite() || ratio <= 0f || ratio == 1f) return
        for (entry in tracks) entry.setValue(entry.value.enlarged(ratio))
        previous = tracks.values.mapNotNull { it.track.takeIf { track -> track.lastSeenMs == lastTimestamp } }
    }

    /** Clear session state before a new camera pass. */
    fun reset() {
        tracks.clear()
        hadConsensus = false
        previous = emptyList()
        nextId = 1
        lastTimestamp = -1L
    }

    /** Returns only observed leaves. Predicted boxes must never contribute evidence. */
    fun update(
        detections: List<LeafDetection>,
        timestampMs: Long,
        depth: ArDepthSnapshot? = null,
        locked: Int? = null,
    ): List<LeafTrack> {
        if (timestampMs <= lastTimestamp) return emptyList()
        tracks.values.removeAll {
            val ttl = when {
                it.track.stableDepth -> DEPTH_TTL_MS
                it.track.id == locked -> LOCK_TTL_MS
                else -> IMAGE_TTL_MS
            }
            timestampMs - it.track.lastSeenMs >= ttl
        }
        strong.clear()
        weak.clear()
        unmatched.clear()
        for (detection in detections) {
            if (!detection.box.valid || detection.score !in keepScore..1f) continue
            if (detection.score >= startScore) strong.add(detection) else weak.add(detection)
        }
        if (detections.size > positions.size) {
            positions = arrayOfNulls(detections.size)
            used = BooleanArray(positions.size)
        }
        val shift = if (timestampMs - lastTimestamp < IMAGE_TTL_MS) pan.estimate(previous, strong, hadConsensus) else null
        hadConsensus = shift != null
        shift?.let { (dx, dy) ->
            for (motion in tracks.values) {
                motion.carried = (motion.carried ?: motion.track.box).shifted(dx, dy)
            }
        }
        associate(strong, timestampMs, depth)
        associate(weak, timestampMs, depth)
        for (track in unmatched) tracks[track.id] = Motion(track)
        lastTimestamp = timestampMs
        previous = tracks.values.mapNotNull { it.track.takeIf { track -> track.lastSeenMs == timestampMs } }
        return previous
    }

    private fun associate(
        detections: List<LeafDetection>,
        now: Long,
        depth: ArDepthSnapshot?,
    ) {
        if (detections.isEmpty()) return
        matches.clear()
        spatial.clear()
        recovery.clear()
        used.fill(false, 0, detections.size)
        // Most leaves just agreed on where the picture moved. A box that far from its place is another leaf.
        val reach = if (hadConsensus) CONSENSUS_REACH else RECOVERY_REACH
        for (i in detections.indices) positions[i] = depth?.position(detections[i].box)
        for ((id, motion) in tracks) {
            if (motion.track.lastSeenMs == now) continue
            val stale = now - motion.track.lastSeenMs >= IMAGE_TTL_MS
            if (stale && detections === weak) continue
            val predicted = motion.predict(now)
            for ((index, detection) in detections.withIndex()) {
                val before = motion.track.world
                val point = positions[index]
                if (before != null && point != null) {
                    val distance = before.distanceTo(point)
                    if (distance > MAX_DRIFT_METERS * 2f) continue
                    if (motion.track.stableDepth &&
                        detection.score >= startScore &&
                        distance <= MAX_DRIFT_METERS &&
                        depth?.reprojectsInside(before, detection.box) == true
                    ) {
                        spatial += Match(id, index, 2f)
                    }
                }
                // Stable AR tracks still require depth beyond the image window.
                if (stale && motion.track.stableDepth) continue
                // Prefer the extrapolation. Keep a discounted stationary hypothesis
                // for a sudden stop, especially after an occlusion.
                val overlap = predicted.iou(detection.box)
                val stationary = if (motion.carried == null) 0.8f * motion.track.box.iou(detection.box) else 0f
                val iou = maxOf(overlap, stationary)
                if (!stale && iou >= minimumIou) {
                    matches.add(Match(id, index, iou))
                } else if (detections === strong && predicted.similarSize(detection.box)) {
                    val dx = abs(predicted.centerX - detection.box.centerX)
                    val dy = abs(predicted.centerY - detection.box.centerY)
                    val near = dx <= minOf(reach, predicted.width * 0.85f) && dy <= minOf(reach, predicted.height * 0.85f)
                    if (near && (!stale || overlap >= minimumIou)) recovery.add(Match(id, index, 0f))
                }
            }
        }
        // Reject ambiguous depth matches in either direction. A merge of two
        // physical leaves could otherwise combine unrelated classification votes.
        addUnique(spatial)
        matches.sortWith(ranked)
        fun assign(match: Match) {
            val (id, index) = match
            val track = tracks.getValue(id)
            if (used[index] || track.track.lastSeenMs == now) return
            tracks[id] = track.matched(detections[index], now, positions[index])
            used[index] = true
        }
        matches.forEach(::assign)
        // Only unmatched endpoints can compete for a low-overlap recovery.
        if (recovery.isNotEmpty()) {
            recovery.removeAll { used[it.index] || tracks.getValue(it.id).track.lastSeenMs == now }
            matches.clear()
            addUnique(recovery)
            matches.forEach(::assign)
        }
        if (detections === strong) {
            for ((index, detection) in detections.withIndex()) {
                if (!used[index]) unmatched.add(LeafTrack(nextId++, detection.box, detection.score, now, positions[index]))
            }
        }
    }

    private fun addUnique(options: List<Match>) {
        if (options.isEmpty()) return
        val choices = options.groupingBy { it.id }.eachCount()
        val contenders = options.groupingBy { it.index }.eachCount()
        options.filterTo(matches) { choices[it.id] == 1 && contenders[it.index] == 1 }
    }

    internal companion object {
        const val START_SCORE = 0.5f
        const val IMAGE_TTL_MS = 1_000L
        private const val LOCK_TTL_MS = 1_800L
        private const val DEPTH_TTL_MS = 5_000L
        private const val MAX_DRIFT_METERS = 0.025f

        /** Largest centre offset of a low-overlap match: two bins of the pan vote, or a wide search without one. */
        private const val CONSENSUS_REACH = 1f / 16
        private const val RECOVERY_REACH = 0.12f
    }
}
