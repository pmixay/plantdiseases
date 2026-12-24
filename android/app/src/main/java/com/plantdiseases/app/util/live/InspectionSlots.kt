package com.plantdiseases.app.util.live

/** One whole leaf of the current image that could be photographed and judged. */
internal data class InspectionOption(
    val track: LeafTrack,
    val collected: Boolean = false,
    val locked: Boolean = false,
    /** What the last look at this leaf measured, and when that was. */
    val quality: Quality? = null,
    val attemptedMs: Long? = null,
) {
    val size get() = minOf(track.box.width, track.box.height)
    val tooSmall get() = quality?.tooSmall == true
}

/** Which leaves of one image get a crop, before any of the work is done. */
internal object InspectionSlots {
    private const val LIMIT = 2
    private const val STILL_LIMIT = 12
    private const val SMALL_RETRY_MS = 300L
    private const val IMPROVE_MS = 700L

    private val order = compareByDescending<InspectionOption> { it.locked }
        .thenByDescending { it.attemptedMs == null }
        .thenBy { it.tooSmall }
        .thenBy { it.attemptedMs ?: 0L }
        .thenByDescending { it.size }

    fun choose(options: List<InspectionOption>, now: Long, still: Boolean = false): List<InspectionOption> {
        val (collected, open) = options.partition { it.collected }
        if (still) return open.sortedWith(order).take(STILL_LIMIT)
        val chosen = open
            .filter { it.locked || !it.tooSmall || now - (it.attemptedMs ?: 0L) >= SMALL_RETRY_MS }
            .sortedWith(order)
            .take(LIMIT)
        if (chosen.size == LIMIT) return chosen
        // A collected leaf may get a better photo, one at a time and never at the cost of a new leaf.
        val better = collected
            .filter { now - (it.attemptedMs ?: 0L) >= IMPROVE_MS }
            .minWithOrNull(compareByDescending<InspectionOption> { it.locked }.thenBy { it.attemptedMs ?: 0L })
        return if (better == null) chosen else chosen + better
    }
}
