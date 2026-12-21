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

    /** Allow a source pixel of rounding, but never penalize a real image boundary. */
    fun truncated(local: Box, frame: LeafTile): Boolean {
        val horizontal = (x > 0 && local.left * width <= 1f) ||
            (x + width < frame.width && local.right * width >= width - 1f)
        val vertical = (y > 0 && local.top * height <= 1f) ||
            (y + height < frame.height && local.bottom * height >= height - 1f)
        return horizontal || vertical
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

    private data class Projected(val detection: LeafDetection, val tile: Int, val cut: Boolean)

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
                if (mapped.box.valid) projected.add(Projected(mapped, index, tile.truncated(leaf.box, frame)))
            }
        }
        // A complete observation is already the best confirmation of an edge fragment.
        // Keep its geometry even if the fragment scored higher. Two independent clipped
        // observations can also corroborate each other and compete in the final NMS.
        for (item in projected) if (!item.cut) accepted.add(item.detection)
        val complete = accepted.size
        for ((leaf, tile, cut) in projected) {
            if (!cut || (0 until complete).any { accepted[it].box.iou(leaf.box) > iou }) continue
            if (projected.any { it.cut && it.tile != tile && it.detection.box.iou(leaf.box) > iou }) {
                accepted.add(leaf)
            }
        }
        return DetectorMath.nms(accepted, iou, MAX_MERGED)
    }

    companion object {
        // App budget for matching and drawing. The sidecar still caps each individual inference.
        const val MAX_MERGED = 64
    }
}
