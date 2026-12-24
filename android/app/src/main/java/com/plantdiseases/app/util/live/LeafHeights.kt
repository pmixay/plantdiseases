package com.plantdiseases.app.util.live

/**
 * Which third of the collected leaves each of them sits in, from top to bottom. In AR it comes from
 * their height in space. In 2D it comes from one picture that the measured camera moves put together.
 * A leaf that cannot be placed there has no third, and neither has any when the picture misses most.
 */
internal class LeafHeights(private val ar: Boolean) {
    /** 2D: the collected leaves in the coordinates of the first image of each picture. */
    private val pictures = mutableListOf(mutableMapOf<Int, Box>())

    /** 2D: leads from the newest picture to the view. */
    private var view = FrameShift()

    /** AR: metres, upwards. One depth reading can be of the floor behind a thin leaf. */
    private val space = mutableMapOf<Int, MutableList<Float>>()

    /** Call it for every update, with the collected leaves it shows by their id. */
    fun update(shift: FrameShift?, leaves: Map<Int, LeafTrack>) {
        if (ar) {
            for ((id, track) in leaves) {
                val readings = space.getOrPut(id) { mutableListOf() }
                // A track without a new reading keeps its last place, which must not count again.
                val height = track.world?.y?.takeIf { it != readings.lastOrNull() } ?: continue
                if (readings.size < MAX_READINGS) readings += height
            }
            return
        }
        val next = shift?.let(view::then) ?: again(leaves)
        if (next == null && pictures.last().isNotEmpty()) pictures += mutableMapOf<Int, Box>()
        view = next ?: FrameShift()
        val back = view.inverse()
        for ((id, track) in leaves) pictures.last()[id] = back.apply(track.box)
    }

    /** After a move nobody measured, a leaf that is still in view says where the camera is now. */
    private fun again(leaves: Map<Int, LeafTrack>): FrameShift? {
        val picture = pictures.last()
        val (id, track) = leaves.entries.filter { it.key in picture }.maxByOrNull { it.value.box.height } ?: return null
        val known = picture.getValue(id)
        val scale = track.box.height / known.height
        return FrameShift(
            dx = track.box.centerX - 0.5f - (known.centerX - 0.5f) * scale,
            dy = track.box.centerY - 0.5f - (known.centerY - 0.5f) * scale,
            scale = scale,
        )
    }

    /** 0 upper, 1 middle, 2 lower, for those of the [collected] leaves that can be told apart. */
    fun bands(collected: Set<Int>): Map<Int, Int> {
        val depths: Map<Int, Float>
        val least: Float
        if (ar) {
            depths = space.filter { (id, heights) -> id in collected && heights.isNotEmpty() }
                .mapValues { (_, heights) -> -heights.sorted()[heights.size / 2] }
            least = MIN_METERS
        } else {
            val picture = pictures.maxBy { it.size }.filterKeys { it in collected }
            depths = picture.mapValues { it.value.centerY }
            // Leaves side by side differ by less than one of them is high.
            least = picture.values.sumOf { it.height.toDouble() }.toFloat() / picture.size.coerceAtLeast(1)
        }
        if (depths.size * 2 <= collected.size) return emptyMap()
        val top = depths.values.min()
        val span = depths.values.max() - top
        if (span < least) return emptyMap()
        return depths.mapValues { (_, depth) -> ((depth - top) * 3 / span).toInt().coerceIn(0, 2) }
    }

    private companion object {
        const val MIN_METERS = 0.05f
        const val MAX_READINGS = 99
    }
}
