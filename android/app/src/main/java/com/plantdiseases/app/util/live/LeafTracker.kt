package com.plantdiseases.app.util.live

/** Coordinates in the upright image, normalized to [0, 1] before the preview's crop. */
data class Box(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width get() = right - left
    val height get() = bottom - top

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
)

/**
 * Session-local, single-threaded tracker. Only strong detections can start a track.
 * A weak detection can rescue an unmatched track but can never steal a strong match.
 * Tunable association scores are separate from the detector's own score and NMS gates.
 */
class LeafTracker(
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
    ) {
        fun predict(now: Long): Box {
            // Extrapolate over a short dropout only. A single jittery frame should
            // not send a prediction across the whole screen during a long pause.
            val dt = (now - track.lastSeenMs).coerceAtMost(250L)
            val b = track.box
            return Box(b.left + dt * vx, b.top + dt * vy, b.right + dt * vx, b.bottom + dt * vy)
        }

        fun matched(detection: LeafDetection, now: Long, point: ArWorldPoint?): Motion {
            val b = detection.box
            val old = track.box
            val dt = (now - track.lastSeenMs).toFloat()
            val dx = ((b.left + b.right) - (old.left + old.right)) / 2f
            val dy = ((b.top + b.bottom) - (old.top + old.bottom)) / 2f
            val stable = track.world != null && point != null && point.distanceTo(track.world) <= MAX_DRIFT_METERS
            val next = LeafTrack(track.id, b, detection.score, now, point)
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
        nextId = 1
        lastTimestamp = -1L
    }

    /** Returns only observed leaves. Predicted boxes must never contribute evidence. */
    fun update(detections: List<LeafDetection>, timestampMs: Long, depth: ArDepthSnapshot? = null): List<LeafTrack> {
        if (timestampMs <= lastTimestamp) return emptyList()
        lastTimestamp = timestampMs
        tracks.values.removeAll {
            timestampMs - it.track.lastSeenMs >= if (it.stableDepth) DEPTH_TTL_MS else IMAGE_TTL_MS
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
        associate(strong, timestampMs, depth)
        associate(weak, timestampMs, depth)
        for (track in unmatched) tracks[track.id] = Motion(track)
        return tracks.values.mapNotNull { it.track.takeIf { track -> track.lastSeenMs == timestampMs } }
    }

    private fun associate(
        detections: List<LeafDetection>,
        now: Long,
        depth: ArDepthSnapshot?,
    ) {
        if (detections.isEmpty()) return
        matches.clear()
        spatial.clear()
        used.fill(false, 0, detections.size)
        for (i in detections.indices) positions[i] = depth?.position(detections[i].box)
        for ((id, motion) in tracks) {
            if (motion.track.lastSeenMs == now) continue
            val stale = now - motion.track.lastSeenMs >= IMAGE_TTL_MS
            if (stale && (depth == null || detections === weak)) continue
            val predicted = motion.predict(now)
            for ((index, detection) in detections.withIndex()) {
                val before = motion.track.world
                val point = positions[index]
                if (before != null && point != null) {
                    val distance = before.distanceTo(point)
                    if (distance > MAX_DRIFT_METERS * 2f) continue
                    if (motion.stableDepth &&
                        detection.score >= startScore &&
                        distance <= MAX_DRIFT_METERS &&
                        depth?.reprojectsInside(before, detection.box) == true
                    ) {
                        spatial += Match(id, index, 2f)
                    }
                }
                // A stale motion prediction alone can never recover an ID.
                if (stale) continue
                // Prefer the extrapolation. Keep a discounted stationary hypothesis
                // for a sudden stop, especially after an occlusion.
                val iou = maxOf(
                    predicted.iou(detection.box),
                    0.8f * motion.track.box.iou(detection.box),
                )
                if (iou >= minimumIou) matches.add(Match(id, index, iou))
            }
        }
        // Reject ambiguous depth matches in either direction. A merge of two
        // physical leaves could otherwise combine unrelated classification votes.
        if (spatial.isNotEmpty()) {
            val choices = spatial.groupingBy { it.id }.eachCount()
            val contenders = spatial.groupingBy { it.index }.eachCount()
            spatial.filterTo(matches) { choices[it.id] == 1 && contenders[it.index] == 1 }
        }
        matches.sortWith(ranked)
        for ((id, index) in matches) {
            val track = tracks.getValue(id)
            if (used[index] || track.track.lastSeenMs == now) continue
            tracks[id] = track.matched(detections[index], now, positions[index])
            used[index] = true
        }
        if (detections === strong) {
            for ((index, detection) in detections.withIndex()) {
                if (!used[index]) unmatched.add(LeafTrack(nextId++, detection.box, detection.score, now, positions[index]))
            }
        }
    }

    internal companion object {
        const val IMAGE_TTL_MS = 1_000L
        private const val DEPTH_TTL_MS = 5_000L
        private const val MAX_DRIFT_METERS = 0.025f
    }
}
