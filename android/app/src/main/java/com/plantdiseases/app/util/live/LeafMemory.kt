package com.plantdiseases.app.util.live

/**
 * Recognises a collected leaf that left the view and came back under a new track id. Without this
 * one leaf could fill two places. A wrong match costs one leaf at most and never holds a pass back.
 */
internal class LeafMemory<T : Any> {
    private class Place(var box: Box?, var seenMs: Long, var world: ArWorldPoint?, var appearance: Long?)

    private val places = LinkedHashMap<T, Place>()

    /** Remember where a collected leaf is now. Call it for every update that shows the leaf. */
    fun seen(leaf: T, track: LeafTrack, now: Long) {
        val place = places.getOrPut(leaf) { Place(null, now, null, null) }
        place.box = track.box
        place.seenMs = now
        track.world?.let { place.world = it }
    }

    fun looks(leaf: T, appearance: Long?) {
        if (appearance != null) places[leaf]?.appearance = appearance
    }

    /** The leaf lost its place to another one. */
    fun forget(leaf: T) {
        places.remove(leaf)
    }

    /** Leaves out of view move with the camera too. An unknown camera move makes their place unknown. */
    fun carry(shift: FrameShift?, now: Long) {
        for (place in places.values) {
            val box = place.box ?: continue
            place.box = if (shift == null || now - place.seenMs >= PLACE_TTL_MS) null else shift.apply(box)
        }
    }

    /** A leaf that is out of view and belongs where this new track is, or null. */
    fun find(track: LeafTrack, inView: Set<T>): T? = places.entries.firstOrNull { (leaf, place) ->
        leaf !in inView && place.matches(track)
    }?.key

    /** A leaf that is out of view and looked almost exactly like this crop, or null. Points in space settle it first. */
    fun lookalike(appearance: Long?, world: ArWorldPoint?, inView: Set<T>): T? {
        if (appearance == null) return null
        return places.entries.firstOrNull { (leaf, place) ->
            val known = place.appearance
            leaf !in inView &&
                known != null &&
                (world == null || place.world == null) &&
                (known xor appearance).countOneBits() <= SAME_BITS
        }?.key
    }

    private fun Place.matches(track: LeafTrack): Boolean {
        val here = track.world
        val there = world
        if (here != null && there != null) return here.distanceTo(there) <= SAME_METERS
        val expected = box ?: return false
        return expected.similarSize(track.box) && expected.iou(track.box) >= SAME_IOU
    }

    private companion object {
        const val PLACE_TTL_MS = 10_000L
        const val SAME_IOU = 0.4f
        const val SAME_METERS = 0.04f
        const val SAME_BITS = 6
    }
}
