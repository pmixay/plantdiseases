package com.plantdiseases.app.util.live

/** Main-thread hysteresis. Give a tap priority and let auto-cancel resume continuous AF. */
internal class LeafMetering {
    private var next = 0L
    private var previous: VisibleLeaf? = null

    fun tapped(now: Long) {
        next = now + 5_000
        previous = null
    }

    /** The leaf to focus on: a tapped one, else the largest that still has to be photographed. */
    fun target(leaves: List<VisibleLeaf>, now: Long): Box? {
        if (now < next) return null
        val main = leaves.firstOrNull { it.locked }
            ?: leaves.filter { !it.collected }.maxByOrNull { it.box.width * it.box.height }
            ?: return null
        val last = previous
        if (last != null && main.id == last.id && main.box.iou(last.box) >= 0.6f && now < next + 4_000) {
            return null
        }
        next = now + 4_000
        previous = main
        return main.box
    }
}

/**
 * Puts camera timestamps on the clock of the rest of the app. Sensors count from different starting
 * points, but all images of one camera share one, so a photo can be placed between two video images.
 */
internal class SensorClock {
    private var offsetMs: Long? = null
    private var last = 0L

    /** The time of a video image that arrived at [nowMs]. It always grows. */
    @Synchronized
    fun video(sensorNanos: Long, nowMs: Long): Long {
        val sensorMs = sensorNanos / 1_000_000
        // A few phones report zero or jump when the camera changes its rate.
        val known = offsetMs?.let { sensorMs + it }
            ?.takeIf { it > last && it in nowMs - MAX_ERROR_MS..nowMs + MAX_ERROR_MS }
        val time = known ?: maxOf(nowMs, last + 1)
        if (known == null) offsetMs = time - sensorMs
        last = time
        return time
    }

    /** The time of a photo, or null when its timestamp does not fit between [askedMs] and [nowMs]. */
    @Synchronized
    fun photo(sensorNanos: Long, askedMs: Long, nowMs: Long): Long? {
        val offset = offsetMs ?: return null
        return (sensorNanos / 1_000_000 + offset).takeIf { it in askedMs - MAX_ERROR_MS..nowMs + MAX_ERROR_MS }
    }

    private companion object {
        const val MAX_ERROR_MS = 400L
    }
}

/** When the app may take a full-resolution photo by itself. Main thread. */
internal class StillRule {
    private var askedMs: Long? = null
    private var unused = 0

    /** A photo is being taken or judged. The focus should not move now. */
    var busy = false
        private set

    /** The phone cannot do it, or it failed once. The rest of the pass goes on without. */
    var off = false

    fun due(frame: LiveFrame, steady: Boolean, headroom: Float?, nowMs: Long): Boolean {
        val last = askedMs
        return frame.wantsStill &&
            steady &&
            !off &&
            !busy &&
            (headroom == null || headroom < FramePace.HOT) &&
            (last == null || nowMs - last >= MIN_PAUSE_MS)
    }

    fun asked(nowMs: Long) {
        askedMs = nowMs
        busy = true
    }

    /** [used] is false for a photo nobody can place: the camera moved unmeasured while it was taken. */
    fun settled(used: Boolean) {
        busy = false
        unused = if (used) 0 else unused + 1
        if (unused >= MAX_UNUSED) off = true
    }

    private companion object {
        /** On this phone it would go on like that, and every photo costs time and heat. */
        const val MAX_UNUSED = 2
        const val MIN_PAUSE_MS = 1_500L
    }
}
