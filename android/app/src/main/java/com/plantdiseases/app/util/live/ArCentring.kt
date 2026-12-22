package com.plantdiseases.app.util.live

/** The leaves of the newest detector result, in the view they were found in. */
internal class ArSighting(val timestampMs: Long, val leaves: List<Leaf>) {
    class Leaf(val box: Box, val place: ArWorldPoint?)
}

/** One leaf in the current view. [measured] is its distance in metres, [guess] an estimate from its size. */
internal class ArSpot(val u: Float, val v: Float, val measured: Float?, val guess: Float)

/**
 * Sets the plant centre without a button. Leaves have to be in view for a second while ARCore is
 * tracking. Then the centre is the middle of the leaves at their median distance. When ARCore cannot
 * measure any distance, the size of the leaves gives a rough one, and a measured centre may still
 * replace it for some seconds. Render thread only.
 */
internal class ArCentring {
    private var since: Long? = null
    private var lastReady = 0L
    private var nextTry = 0L
    private var guessedUntil: Long? = null

    fun restart() {
        since = null
        guessedUntil = null
    }

    /**
     * Called for every camera frame. [ready] means tracking and leaves in view. True when it is time
     * to measure, which is a few times per second at most.
     */
    fun due(now: Long, ready: Boolean, centred: Boolean): Boolean {
        if (!ready) {
            if (now - lastReady > GAP_MS) since = null
            return false
        }
        lastReady = now
        val start = since ?: now.also { since = it }
        val open = !centred || now < (guessedUntil ?: Long.MIN_VALUE)
        if (!open || now - start < STEADY_MS || now < nextTry) return false
        nextTry = now + RETRY_MS
        return true
    }

    /** The centre, or null when it is better to wait. [asked]: the person wants it now. */
    fun choose(now: Long, view: ArCameraView, spots: List<ArSpot>, asked: Boolean): ArWorldPoint? {
        if (spots.isEmpty()) return null
        val measured = spots.mapNotNull { it.measured }
        val enough = measured.size >= minOf(ENOUGH, spots.size)
        val waited = guessedUntil == null && now - (since ?: now) >= PATIENCE_MS
        if (!asked && !enough && !waited) return null
        guessedUntil = if (measured.isEmpty()) now + REFINE_MS else null
        val distance = median(measured.ifEmpty { spots.map { it.guess } })
        return view.point(median(spots.map { it.u }), median(spots.map { it.v }), distance).takeIf { it.finite }
    }

    private fun median(values: List<Float>): Float = values.sorted()[values.size / 2]

    companion object {
        /** A usual leaf, for the first guess of a distance. */
        const val LEAF_METERS = 0.1f

        /** A smaller correction would only make the ring around the plant jump. */
        const val MIN_MOVE_METERS = 0.15f
        private const val STEADY_MS = 1_000L
        private const val PATIENCE_MS = 2_500L
        private const val RETRY_MS = 250L
        private const val GAP_MS = 400L
        private const val REFINE_MS = 10_000L
        private const val ENOUGH = 2
    }
}
