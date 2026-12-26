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

    internal fun similarSize(other: Box): Boolean =
        width / other.width in 0.7f..1.43f && height / other.height in 0.7f..1.43f

    internal val valid: Boolean
        get() = left >= 0f && top >= 0f && right <= 1f && bottom <= 1f && width > 0f && height > 0f

    /** The part inside the view, or null when less than [share] of the box is. */
    internal fun inView(share: Float): Box? {
        val seen = Box(left.coerceAtLeast(0f), top.coerceAtLeast(0f), right.coerceAtMost(1f), bottom.coerceAtMost(1f))
        return seen.takeIf { it.valid && it.width * it.height >= share * width * height }
    }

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
internal class LeafTracker(
    private val startScore: Float = 0.5f,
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
        val stableDepth: Boolean = false,
        /** Where the camera moves since then took the leaf. */
        var carried: Box? = null,
        /** A camera move in between is not known. */
        var adrift: Boolean = false,
    ) {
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
            // Many leaves show no feature points in some images. A leaf that is still followed by its
            // box keeps its last known place in space.
            val stable = when {
                point == null -> stableDepth
                track.world == null -> false
                else -> point.distanceTo(track.world) <= MAX_DRIFT_METERS
            }
            val next = LeafTrack(track.id, b, detection.score, now, point ?: track.world)
            // A rescan may be from a different camera pose. The jump across
            // the expired image window is not a velocity for the next frame.
            if (now - track.lastSeenMs >= IMAGE_TTL_MS) return Motion(next, stableDepth = stable)
            // A still is filed right behind the last video image. That is no time to measure a speed.
            if (dt < MIN_STEP_MS) return Motion(next, vx, vy, stable)
            return Motion(next, dx / dt, dy / dt, stable)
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

    /** Retain a stable 3D location for a short rescan. Discard ledgers after expiry. */
    val activeIds: Set<Int> get() = tracks.keys.toSet()

    /** Clear session state before a new camera pass. */
    fun reset() {
        tracks.clear()
        hadConsensus = false
        previous = emptyList()
        nextId = 1
        lastTimestamp = -1L
    }

    /**
     * Returns only observed leaves. Predicted boxes must never contribute evidence. [shift] is the
     * measured camera move since the previous update. Without it the boxes vote for one.
     */
    fun update(
        detections: List<LeafDetection>,
        timestampMs: Long,
        shift: FrameShift? = null,
        depth: ArDepthSnapshot? = null,
        locked: Int? = null,
    ): List<LeafTrack> {
        if (timestampMs <= lastTimestamp) return emptyList()
        tracks.values.removeAll {
            val ttl = when {
                it.stableDepth -> DEPTH_TTL_MS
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
        val recent = timestampMs - lastTimestamp < IMAGE_TTL_MS
        val voted = if (shift == null && recent) pan.estimate(previous, strong, hadConsensus) else null
        hadConsensus = voted != null
        val move = shift ?: voted?.let { (dx, dy) -> FrameShift(dx, dy) }
        for (motion in tracks.values) {
            if (move != null) motion.carried = move.apply(motion.carried ?: motion.track.box) else motion.adrift = true
        }
        // The camera may have swung to the next leaf. The same place on screen proves nothing then,
        // and a new leaf must not take over the check mark and the photo of an old one.
        tracks.values.removeAll {
            it.adrift &&
                !it.stableDepth &&
                it.track.id != locked &&
                timestampMs - it.track.lastSeenMs > ADRIFT_MS
        }
        associate(strong, timestampMs, depth)
        associate(weak, timestampMs, depth)
        for (track in unmatched) tracks[track.id] = Motion(track)
        lastTimestamp = timestampMs
        previous = tracks.values.mapNotNull { it.track.takeIf { track -> track.lastSeenMs == timestampMs } }
        return previous
    }

    /**
     * Leaves the last update missed, where the camera moves put them now. They are for the screen
     * only. A leaf that left the view is gone, and one with an unknown move in between goes sooner.
     */
    fun held(timestampMs: Long): List<LeafTrack> = tracks.values.mapNotNull { motion ->
        val track = motion.track
        val limit = if (motion.adrift) ADRIFT_MS else HOLD_MS
        if (track.lastSeenMs >= lastTimestamp || timestampMs - track.lastSeenMs > limit) return@mapNotNull null
        (motion.carried ?: track.box).inView(0.5f)?.let { track.copy(box = it) }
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
        for (i in detections.indices) positions[i] = depth?.position(detections[i].box)
        for ((id, motion) in tracks) {
            if (motion.track.lastSeenMs == now) continue
            val stale = now - motion.track.lastSeenMs >= IMAGE_TTL_MS
            if (stale && detections === weak) continue
            val predicted = motion.predict(now)
            // Where the camera went is known, so a similar box farther away is another leaf.
            val reach = if (motion.carried != null && !motion.adrift) MOVE_ERROR else MAX_JUMP
            for ((index, detection) in detections.withIndex()) {
                val before = motion.track.world
                val point = positions[index]
                val overlap = predicted.iou(detection.box)
                if (before != null && point != null) {
                    val distance = before.distanceTo(point)
                    // Another depth is another leaf, unless the box has hardly moved: then a few
                    // points of the background were taken for the leaf in one of the two images.
                    val conflict = distance > MAX_DRIFT_METERS * 2f
                    if (conflict && (stale || overlap < SAME_PLACE_IOU)) continue
                    if (motion.stableDepth &&
                        detection.score >= startScore &&
                        distance <= MAX_DRIFT_METERS &&
                        depth?.reprojectsInside(before, detection.box) == true
                    ) {
                        spatial += Match(id, index, 2f)
                    }
                }
                // Stable AR tracks still require depth beyond the image window.
                if (stale && motion.stableDepth) continue
                // Prefer the extrapolation. Keep a discounted stationary hypothesis
                // for a sudden stop, especially after an occlusion.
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

    companion object {
        const val IMAGE_TTL_MS = 1_000L

        /** How long a missed leaf stays on screen. */
        const val HOLD_MS = 600L

        /** How long a missed leaf can still be told by its place when the camera move is unknown. */
        private const val ADRIFT_MS = 250L
        private const val MIN_STEP_MS = 20f
        private const val LOCK_TTL_MS = 1_800L
        private const val DEPTH_TTL_MS = 5_000L
        private const val MAX_DRIFT_METERS = 0.025f
        private const val SAME_PLACE_IOU = 0.6f

        /** How far a missed leaf may turn up from its place, in shares of the view. */
        private const val MAX_JUMP = 0.12f
        private const val MOVE_ERROR = 1f / 16
    }
}
