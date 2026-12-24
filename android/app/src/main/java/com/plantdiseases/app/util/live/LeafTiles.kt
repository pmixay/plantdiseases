package com.plantdiseases.app.util.live

import kotlin.math.roundToInt

/** Coordinates are integer bounds in the same upright frame inspected by Aqua. */
internal data class LeafTile(val x: Int, val y: Int, val width: Int, val height: Int) {
    fun project(local: Box, frame: LeafTile) = Box(
        (x + local.left * width) / frame.width,
        (y + local.top * height) / frame.height,
        (x + local.right * width) / frame.width,
        (y + local.bottom * height) / frame.height,
    )

    /**
     * The sides on which this tile cuts the leaf, as bits. Allow a source pixel of rounding, but
     * never penalize a real image boundary.
     */
    fun cuts(local: Box, frame: LeafTile): Int {
        var sides = 0
        if (x > 0 && local.left * width <= 1f) sides = sides or LEFT
        if (y > 0 && local.top * height <= 1f) sides = sides or TOP
        if (x + width < frame.width && local.right * width >= width - 1f) sides = sides or RIGHT
        if (y + height < frame.height && local.bottom * height >= height - 1f) sides = sides or BOTTOM
        return sides
    }

    private companion object {
        const val LEFT = 1
        const val TOP = 2
        const val RIGHT = 4
        const val BOTTOM = 8
    }
}

internal class LeafTiles(width: Int, height: Int) {
    val frame = LeafTile(0, 0, width, height)

    // Two 5/9 spans overlap by 1/9 of the frame, or 20% of each tile.
    private val w = (width * 5 / 9f).roundToInt()
    private val h = (height * 5 / 9f).roundToInt()
    val corners = List(4) {
        LeafTile((it % 2) * (width - w), (it / 2) * (height - h), w, h)
    }

    private var cursor = 0

    fun next(accelerated: Boolean): IntRange {
        if (accelerated) return corners.indices
        val index = cursor
        cursor = (cursor + 1) % corners.size
        return index..index
    }

    private class Projected(val detection: LeafDetection, val tile: Int, val cuts: Int) {
        /** Two tiles that end at the same line cut the same slice, so they are one observation. */
        fun confirms(other: Projected, iou: Float) = cuts != 0 &&
            (cuts and other.cuts) == 0 &&
            tile != other.tile &&
            detection.box.iou(other.detection.box) > iou
    }

    private val projected = ArrayList<Projected>()
    private val accepted = ArrayList<LeafDetection>()

    /** Invoke [detect] once per region. Its results have already passed the per-run NMS and cap. */
    fun merge(
        accelerated: Boolean,
        iou: Float,
        tiled: Boolean = true,
        detect: (LeafTile) -> List<LeafDetection>,
    ): List<LeafDetection> {
        projected.clear()
        accepted.clear()
        accepted.addAll(detect(frame))
        if (!tiled) return accepted.take(MAX_MERGED)
        for (index in next(accelerated)) {
            val tile = corners[index]
            for (leaf in detect(tile)) {
                val mapped = LeafDetection(tile.project(leaf.box, frame), leaf.score)
                if (mapped.box.valid) projected.add(Projected(mapped, index, tile.cuts(leaf.box, frame)))
            }
        }
        // A complete observation is already the best confirmation of an edge fragment.
        // Keep its geometry even if the fragment scored higher. Two independent clipped
        // observations can also corroborate each other and compete in the final NMS.
        for (item in projected) if (item.cuts == 0) accepted.add(item.detection)
        val complete = accepted.size
        for (item in projected) {
            val leaf = item.detection
            if (item.cuts == 0 || (0 until complete).any { sliceOf(accepted[it].box, leaf.box, iou) }) continue
            if (projected.any { it.confirms(item, iou) }) accepted.add(leaf)
        }
        return DetectorMath.nms(accepted, iou, MAX_MERGED)
    }

    /** A narrow slice of a whole leaf overlaps it too little for the NMS, but lies inside it. */
    private fun sliceOf(whole: Box, fragment: Box, iou: Float): Boolean {
        if (whole.iou(fragment) > iou) return true
        val w = minOf(whole.right, fragment.right) - maxOf(whole.left, fragment.left)
        val h = minOf(whole.bottom, fragment.bottom) - maxOf(whole.top, fragment.top)
        return w > 0f && h > 0f && w * h > MAX_INSIDE * fragment.width * fragment.height
    }

    companion object {
        // App budget for matching and drawing. The sidecar still caps each individual inference.
        const val MAX_MERGED = 64
        private const val MAX_INSIDE = 0.8f
    }
}
