package com.plantdiseases.app.util.live

/** Why a pass ended. Each reason sends the photos the pass has. */
internal enum class EndReason {
    /** Every wanted leaf is settled, no suspicion is open and no other leaf came into view for a moment. */
    COVERED,

    /** Nothing new came for a while, and there are enough photos. */
    IDLE,

    /** The pass reached its longest time. */
    TIME,

    /** The user finished it, with at least one photo. */
    USER,
}

/** The worker may finish another frame before the main thread handles the end of a pass. */
internal class LiveFrameGate {
    @Volatile
    private var nextAt = 0L

    fun ready(now: Long) = now >= nextAt

    fun stop() {
        nextAt = Long.MAX_VALUE
    }

    fun recorded(now: Long, headroom: Float?, frame: LiveFrame?) {
        if (frame?.endReason != null) {
            stop()
        } else {
            nextAt = now + FramePace.intervalMs(headroom)
        }
    }
}

/**
 * The one place that decides when a pass ends by itself. One instance per pass. Without any leaf
 * photo a pass never ends, because there would be nothing to send.
 */
internal class LiveCoverage {
    // Scanning time, not the clock: a pause between two updates must not end the pass.
    private var elapsed = 0L
    private var last: Long? = null
    private var firstLeaf: Long? = null
    private var firstPhoto: Long? = null
    private var newest = 0L
    private var progress = 0
    private var wanted = 0

    /**
     * [progress] counts first photos, settled leaves, credits and camera angles, and only grows.
     * [blocked] is a tapped leaf in view that has no photo yet: only the longest time passes it.
     */
    fun update(now: Long, frame: LiveFrame, progress: Int, blocked: Boolean): EndReason? {
        elapsed += (now - (last ?: now)).coerceIn(0L, LiveTuning.MAX_STEP_MS)
        last = now
        if (progress > this.progress) {
            this.progress = progress
            newest = elapsed
        }
        if (frame.leaves.isNotEmpty() && firstLeaf == null) firstLeaf = elapsed
        if (frame.photos > 0 && firstPhoto == null) firstPhoto = elapsed
        // The goal fades while the phone looks away. The plant still has as many leaves.
        if (frame.leaves.isNotEmpty() && frame.target > 0) wanted = frame.target
        val photographed = firstPhoto ?: return null
        return when {
            !blocked && covered(frame) -> EndReason.COVERED
            elapsed - photographed >= LiveTuning.MAX_SCAN_MS -> EndReason.TIME
            !blocked && idle(frame) -> EndReason.IDLE
            else -> null
        }
    }

    /**
     * The goal counts only leaves seen so far, and the first ones in view settle within a second. A
     * sample and an AR walk take their time already.
     */
    private fun covered(frame: LiveFrame): Boolean = frame.covered &&
        (frame.scanType == ScanType.SAMPLE || frame.angles != null || elapsed - newest >= LiveTuning.COVERED_QUIET_MS)

    private fun idle(frame: LiveFrame): Boolean {
        val leaf = firstLeaf ?: return false
        return frame.photos >= minOf(LiveTuning.MIN_PHOTOS, wanted) &&
            elapsed - newest >= LiveTuning.IDLE_FINISH_MS &&
            elapsed - leaf >= LiveTuning.MIN_SCAN_MS
    }
}
