package com.plantdiseases.app.util.live

import kotlin.math.max
import kotlin.math.roundToInt

/** Coordinates are integer bounds in the same upright frame inspected by Aqua. */
internal data class LeafTile(val x: Int, val y: Int, val width: Int, val height: Int) {
    fun project(local: Box, frame: LeafTile) = Box(
        (x + local.left * width) / frame.width,
        (y + local.top * height) / frame.height,
        (x + local.right * width) / frame.width,
        (y + local.bottom * height) / frame.height,
    )

    /** Allow a source pixel of rounding, but never penalize a real image boundary. */
    fun truncated(local: Box, frame: LeafTile): Boolean {
        val horizontal = (x > 0 && local.left * width <= 1f) ||
            (x + width < frame.width && local.right * width >= width - 1f)
        val vertical = (y > 0 && local.top * height <= 1f) ||
            (y + height < frame.height && local.bottom * height >= height - 1f)
        return horizontal || vertical
    }
}

/** What the detector found in one part of an image, in coordinates of that part. */
internal class TileLeaves(val tile: LeafTile, val leaves: List<LeafDetection>)

/**
 * The parts of one image size that show small leaves larger to the detector. A phone held upright
 * shows a tall picture, where two halves already use the whole detector input. Four corners of it
 * would be no sharper and take twice as many runs.
 */
internal class LeafTiles(width: Int, height: Int) {
    val frame = LeafTile(0, 0, width, height)

    // Two 5/9 spans overlap by 1/9 of the frame, or 20% of each tile.
    private val w = (width * 5 / 9f).roundToInt()
    private val h = (height * 5 / 9f).roundToInt()
    val parts: List<LeafTile> = when {
        height >= width * LONG -> listOf(LeafTile(0, 0, width, h), LeafTile(0, height - h, width, h))
        width >= height * LONG -> listOf(LeafTile(0, 0, w, height), LeafTile(width - w, 0, w, height))
        else -> List(4) { LeafTile((it % 2) * (width - w), (it / 2) * (height - h), w, h) }
    }

    /** Whether a leaf is so small in the whole image that a part of it helps the detector. */
    fun small(box: Box): Boolean =
        max(box.width * frame.width, box.height * frame.height) < SMALL * max(frame.width, frame.height)

    /**
     * One list of leaves from the whole image and any parts of it. A leaf cut by the inner edge of a
     * part is dropped: the whole image shows it complete.
     */
    fun merge(whole: List<LeafDetection>, parts: List<TileLeaves>, iou: Float): List<LeafDetection> {
        if (parts.isEmpty()) return whole.take(MAX_MERGED)
        val all = ArrayList(whole)
        for (part in parts) {
            for (leaf in part.leaves) {
                val mapped = part.tile.project(leaf.box, frame)
                if (mapped.valid && !part.tile.truncated(leaf.box, frame)) all.add(LeafDetection(mapped, leaf.score))
            }
        }
        return DetectorMath.nms(all, iou, MAX_MERGED)
    }

    companion object {
        // App budget for matching and drawing. The sidecar still caps each individual inference.
        const val MAX_MERGED = 64
        private const val LONG = 1.7f
        private const val SMALL = 0.12f
    }
}

/**
 * Decides whether an update spends a second run on one part of the image. The whole image runs every
 * time. The parts take turns, so a leaf only one of them shows is found again before it fades.
 */
internal class TileRule {
    private var updates = 0
    private var cursor = -1

    /** The part to add to the next update, or null. [leaves] are what the last update found. */
    fun next(tiles: LeafTiles, leaves: List<LeafDetection>, headroom: Float?, slow: Boolean): Int? {
        updates++
        val helps = leaves.isEmpty() || leaves.size >= MANY || leaves.any { tiles.small(it.box) }
        val every = when {
            headroom != null && headroom >= FramePace.HOT -> if (helps) 6 else 24
            headroom != null && headroom >= FramePace.WARM -> if (helps) 3 else 12
            // The whole image finds a leaf held into view. Keep half of the updates quick for it.
            leaves.isEmpty() || (helps && slow) -> 2
            helps -> 1
            else -> 8
        }
        if (updates < every) return null
        updates = 0
        cursor = (cursor + 1) % tiles.parts.size
        return cursor
    }

    private companion object {
        const val MANY = 6
    }
}
