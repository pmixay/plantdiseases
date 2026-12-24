package com.plantdiseases.app.util.live

/**
 * Which third of the collected leaves each of them sits in, from top to bottom. In AR it comes from
 * their height in space. In 2D it comes from one picture that the measured camera moves put together.
 * A leaf that cannot be placed there has no third, and neither has any when the picture misses most.
 * See [PhoneTilt] for the images that cannot place a leaf.
 */
internal class LeafHeights(private val ar: Boolean) {
    /** 2D: the collected leaves in the coordinates of the first image of each picture. */
    private val pictures = mutableListOf(mutableMapOf<Int, Box>())

    /** 2D: leads from the newest picture to the view. */
    private var view = FrameShift()

    /** 2D: see [LeafUpdate.aspect]. */
    private var aspect = 1f

    /** AR: metres, upwards. One depth reading can be of the floor behind a thin leaf. */
    private val space = mutableMapOf<Int, MutableList<Float>>()

    /**
     * Call it for every update, with the collected leaves it shows by their id. In 2D every image
     * says where the camera went, but only one taken [upright] says where the leaves are.
     */
    fun update(shift: FrameShift?, leaves: Map<Int, LeafTrack>, upright: Boolean = true, aspect: Float = 1f) {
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
        if (!upright) return
        this.aspect = aspect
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
            // Leaves on one level differ by less than one of them is long. Its height in the picture is no
            // measure: seen a little from above, a flat leaf is as foreshortened as the way to the next one.
            least = picture.values.sumOf { maxOf(it.height, it.width * aspect).toDouble() }.toFloat() /
                picture.size.coerceAtLeast(1)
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
