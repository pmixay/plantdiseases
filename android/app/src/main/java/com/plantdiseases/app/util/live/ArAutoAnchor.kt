package com.plantdiseases.app.util.live

import kotlin.math.hypot

/** A point in the upright camera image, normalized to [0, 1]. */
internal data class AnchorPoint(val x: Float, val y: Float)

/**
 * Says when to hit-test for the plant's anchor, and where. It aims at the leaf closest to the
 * middle of all leaves, because a point between leaves can hit the wall behind them. When that
 * finds no surface, the next try takes the middle of the frame.
 */
internal class ArAutoAnchor {
    private var nextAt = 0L
    private var attempts = 0

    /** Null while there is nothing to do. A lost anchor starts the search again. */
    fun point(now: Long, tracking: Boolean, anchored: Boolean, leaves: List<Box>): AnchorPoint? {
        if (anchored) attempts = 0
        if (anchored || !tracking || leaves.isEmpty() || now < nextAt) return null
        nextAt = now + LiveTuning.ANCHOR_RETRY_MS
        if (attempts++ % 2 == 1) return CENTRE
        val x = leaves.sumOf { it.centerX.toDouble() } / leaves.size
        val y = leaves.sumOf { it.centerY.toDouble() } / leaves.size
        val nearest = leaves.minBy { hypot(it.centerX - x, it.centerY - y) }
        return AnchorPoint(nearest.centerX, nearest.centerY)
    }

    private companion object {
        val CENTRE = AnchorPoint(0.5f, 0.5f)
    }
}
