package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LiveUploadTest {
    private val box = Box(0.1f, 0.1f, 0.9f, 0.9f)

    private fun leaf(vararg photos: Int) = LiveCandidate(
        photos.first(),
        1L,
        box,
        audit = false,
        band = null,
        bytes = jpeg(photos.first()),
        sides = photos.drop(1).map { LeafPhoto(jpeg(it), box, 800, 600) },
    ) { _, _ -> true }

    private fun jpeg(id: Int) = ByteArray(10) { id.toByte() }

    private fun ids(upload: LiveUpload) = upload.frames.map { it.first().toInt() }

    @Test
    fun photosGoLeafByLeafWithTheBestOneFirst() {
        val upload = LiveUpload.of(listOf(leaf(1, 2, 3), leaf(4), leaf(5, 6)))
        assertEquals(listOf(1, 2, 3, 4, 5, 6), ids(upload))
        assertEquals(listOf(3, 1, 2), upload.views)
    }

    @Test
    fun onePhotoForEachLeafIsWhatEveryServerUnderstands() {
        val upload = LiveUpload.of(listOf(leaf(1), leaf(2)))
        assertEquals(listOf(1, 2), ids(upload))
        assertNull(upload.views)
    }

    @Test
    fun aBatchThatIsTooLargeLosesSidesFromTheEndAndNeverALeaf() {
        val leaves = listOf(leaf(1, 2, 3), leaf(4, 5, 6), leaf(7, 8))
        val smaller = LiveUpload.of(leaves, limit = 70)
        assertEquals(listOf(1, 2, 3, 4, 5, 7, 8), ids(smaller))
        assertEquals(listOf(3, 2, 2), smaller.views)
        assertEquals(listOf(2, 1, 1), LiveUpload.of(leaves, limit = 40).views)
        val least = LiveUpload.of(leaves, limit = 1)
        assertEquals(listOf(1, 4, 7), ids(least))
        assertNull(least.views)
    }
}
