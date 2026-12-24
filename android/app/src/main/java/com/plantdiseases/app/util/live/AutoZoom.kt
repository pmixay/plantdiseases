package com.plantdiseases.app.util.live

/** A visible leaf and the short side of its crop in camera pixels. */
internal data class LeafSize(val box: Box, val shortSidePx: Int)

/**
 * Zooms in when every leaf is too small for a photo, and back out when a step lost the leaves or
 * made one fill the frame. One instance per 2D pass. The caller sets the returned ratio on the
 * camera and tells the pass about it, so tracks keep their identity.
 */
internal class AutoZoom(maxRatio: Float = LiveTuning.ZOOM_MAX) {
    private val limit = maxRatio.coerceAtMost(LiveTuning.ZOOM_MAX)
    private var smallSince: Long? = null
    private var lostSince: Long? = null
    private var changes = 0
    private var manual = false

    /** The new zoom ratio, or null to leave the camera alone. A pinch leaves the zoom to the user. */
    fun update(now: Long, leaves: List<LeafSize>, ratio: Float, pinched: Boolean): Float? {
        if (pinched) manual = true
        if (manual) return null
        val small = leaves.isNotEmpty() && leaves.all { it.shortSidePx < LiveTuning.PHOTO_MIN_SIDE }
        smallSince = if (small) smallSince ?: now else null
        lostSince = if (leaves.isEmpty()) lostSince ?: now else null
        val large = leaves.any { maxOf(it.box.width, it.box.height) > LiveTuning.ZOOM_LARGE }
        val zoomed = changes > 0 && ratio > 1f
        // The way back out stays open after the last change, or the pass could end up looking at a close-up of nothing.
        val next = when {
            zoomed && (large || lasted(lostSince, now, LiveTuning.ZOOM_LOST_MS)) ->
                (ratio / LiveTuning.ZOOM_STEP).coerceAtLeast(1f)
            changes < LiveTuning.ZOOM_CHANGES && ratio < limit && lasted(smallSince, now, LiveTuning.ZOOM_WAIT_MS) ->
                (ratio * LiveTuning.ZOOM_STEP).coerceAtMost(limit)
            else -> return null
        }
        changes++
        smallSince = null
        lostSince = null
        return next
    }

    private fun lasted(since: Long?, now: Long, wait: Long) = since != null && now - since >= wait

    companion object {
        /** An object Aqua refuses at full size is no leaf to zoom for, and must not hold the zoom back. */
        fun sizes(leaves: List<VisibleLeaf>, width: Int, height: Int): List<LeafSize> = leaves
            .map { it to minOf(it.box.width * width, it.box.height * height).toInt() }
            .filterNot { (leaf, side) -> leaf.skipped && side >= LiveTuning.PHOTO_MIN_SIDE }
            .map { (leaf, side) -> LeafSize(leaf.box, side) }
    }
}
