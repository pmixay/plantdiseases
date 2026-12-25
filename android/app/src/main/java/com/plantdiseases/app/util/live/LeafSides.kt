package com.plantdiseases.app.util.live

import kotlin.math.abs

/**
 * The photos of one leaf, each from another side, so that a spot hidden by glare or by the shape of
 * the leaf in one of them shows in the next. The server judges all of them together.
 */
internal class LeafSides(private val limit: Int) {
    /** How a look saw the leaf. [size] is the short side of the leaf in pixels. */
    class View(val rank: Float, val pose: LeafPose?, val appearance: Long?, val size: Int)

    private class Side(val view: View, val timestampMs: Long, val photo: LeafPhoto)

    private val kept = ArrayList<Side>(limit)

    val count get() = kept.size
    val missing get() = (limit - kept.size).coerceAtLeast(0)

    /** Whether a photo from here is known to show another side, before any work is done for it. */
    fun turned(pose: LeafPose?): Boolean = kept.all { side ->
        comparable(side.view.pose, pose) { it >= SIDE_DEGREES } == true
    }

    /** Whether the photo of this look is worth its time. */
    fun wants(look: View): Boolean {
        val alike = kept.filter { !differ(it.view, look) }
        return when (alike.size) {
            0 -> missing > 0
            1 -> look.rank >= alike.single().view.rank + VISIBLE_GAIN
            // Between two sides it would only bring them closer together.
            else -> false
        }
    }

    /** Takes the place of the photo of the same side, or a free one, or the one of the weakest photo. */
    fun put(look: View, timestampMs: Long, photo: LeafPhoto) {
        val same = kept.filter { !differ(it.view, look) }
            .minByOrNull { side -> comparable(side.view.pose, look.pose) { it } ?: 0f }
        val old = same ?: if (missing > 0) null else kept.minByOrNull { it.view.rank }
        if (old != null) kept.remove(old)
        kept.add(Side(look, timestampMs, photo))
    }

    /** All photos except the one taken at [bestMs], the better ones first. */
    fun others(bestMs: Long?): List<LeafPhoto> = kept
        .filter { it.timestampMs != bestMs }
        .sortedByDescending { it.view.rank }
        .map { it.photo }

    fun clear() = kept.clear()

    /** Whether two looks show different sides of the leaf. */
    private fun differ(one: View, other: View): Boolean {
        val change = if (one.appearance == null || other.appearance == null) {
            0
        } else {
            (one.appearance xor other.appearance).countOneBits()
        }
        // Somebody can also hold the phone still and turn the leaf.
        return comparable(one.pose, other.pose) { it >= SIDE_DEGREES || change >= TURNED_BITS }
            // Without a known direction, both the picture and the size of the leaf have to change.
            ?: (change >= OTHER_BITS && abs(one.size.toFloat() / other.size - 1f) >= OTHER_SIZE)
    }

    /** What [say] makes of the angle between two lines of sight. Null when they were not measured alike. */
    private fun <T : Any> comparable(one: LeafPose?, other: LeafPose?, say: (Float) -> T): T? {
        if (one == null || other == null || !one.valid || !other.valid) return null
        return if (one.leafRelative == other.leafRelative) say(one.angleTo(other)) else null
    }

    companion object {
        /** At arm's length from a leaf this is a step of about ten centimetres. */
        const val SIDE_DEGREES = 15f
        private const val VISIBLE_GAIN = 0.1f

        /** Unrelated pictures differ in about 32 of the 64 bits, two of one leaf from one place in 10 or so. */
        private const val TURNED_BITS = 24
        private const val OTHER_BITS = 10
        private const val OTHER_SIZE = 0.15f
    }
}
