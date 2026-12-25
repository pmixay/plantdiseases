package com.plantdiseases.app.util.live

/** One whole leaf of the current image that could be photographed and judged. */
internal data class InspectionOption(
    val track: LeafTrack,
    val collected: Boolean = false,
    val locked: Boolean = false,
    /** What the last look at this leaf measured, and when that was. */
    val quality: Quality? = null,
    val attemptedMs: Long? = null,
    /** Collected, and photos from other sides are still missing. */
    val partial: Boolean = false,
    /** From here the camera sees such a side. */
    val turned: Boolean = false,
    /** Its last look or the votes so far found something. */
    val suspicious: Boolean = false,
) {
    val size get() = minOf(track.box.width, track.box.height)
    val tooSmall get() = quality?.tooSmall == true

    /** Every leaf gets a first look before any gets its second, so that no sick one is overlooked. */
    val turn
        get() = when {
            locked -> 0
            !collected && attemptedMs == null -> 1
            collected && suspicious -> 2
            collected -> 3
            else -> 4
        }
}

/** Which leaves of one image get a crop, before any of the work is done. */
internal object InspectionSlots {
    private const val LIMIT = 2
    private const val STILL_LIMIT = 12
    private const val SMALL_RETRY_MS = 300L
    private const val SIDE_RETRY_MS = 200L
    private const val IMPROVE_MS = 700L

    private val order = compareBy<InspectionOption> { it.turn }
        .thenBy { it.tooSmall }
        .thenBy { it.attemptedMs ?: 0L }
        .thenByDescending { it.size }

    fun choose(options: List<InspectionOption>, now: Long, still: Boolean = false): List<InspectionOption> {
        val (collected, open) = options.partition { it.collected }
        if (still) return open.sortedWith(order).take(STILL_LIMIT)
        val fresh = open.filter { it.locked || !it.tooSmall || now - (it.attemptedMs ?: 0L) >= SMALL_RETRY_MS }
        // The person moves on, so a side that is in view now goes before a leaf that failed before.
        val (sides, rest) = collected.partition { it.turned && now - (it.attemptedMs ?: 0L) >= SIDE_RETRY_MS }
        val chosen = (fresh + sides).sortedWith(order).take(LIMIT)
        if (chosen.size == LIMIT) return chosen
        // A collected leaf may get a better photo, one at a time and never at the cost of a new leaf.
        val better = rest
            .filter { now - (it.attemptedMs ?: 0L) >= IMPROVE_MS }
            .minWithOrNull(
                compareByDescending<InspectionOption> { it.locked }
                    .thenByDescending { it.partial }
                    .thenBy { it.attemptedMs ?: 0L },
            )
        return if (better == null) chosen else chosen + better
    }
}
