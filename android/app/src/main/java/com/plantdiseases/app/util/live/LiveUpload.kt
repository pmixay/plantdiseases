package com.plantdiseases.app.util.live

/** The photos of a pass in the order the server reads them: leaf by leaf, the best photo of each first. */
internal class LiveUpload(
    val frames: List<ByteArray>,
    /** How many photos each leaf has. Null when each has one, which every server understands. */
    val views: List<Int>?,
) {
    companion object {
        /** The server refuses a request above 12 MB. The rest is for the parts around the photos. */
        const val MAX_BYTES = 11 * 1024 * 1024

        /** Copies every photo, so not on the main thread. */
        fun of(leaves: List<LiveCandidate>, limit: Int = MAX_BYTES): LiveUpload {
            val photos = leaves.map { leaf -> MutableList(leaf.photoCount) { leaf.jpegAt(it) } }
            var size = photos.sumOf { leaf -> leaf.sumOf { it.size } }
            while (size > limit) {
                // The least suspicious leaves are last. They give up a side first, and no leaf its best photo.
                val most = photos.maxOfOrNull { it.size } ?: break
                if (most < 2) break
                size -= photos.last { it.size == most }.removeAt(most - 1).size
            }
            return LiveUpload(photos.flatten(), photos.map { it.size }.takeIf { counts -> counts.any { it > 1 } })
        }
    }
}
