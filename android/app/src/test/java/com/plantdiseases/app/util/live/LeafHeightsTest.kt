package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LeafHeightsTest {
    private val flat = LeafHeights(ar = false)
    private val space = LeafHeights(ar = true)
    private val still = FrameShift()
    private val all = setOf(1, 2, 3)

    private fun leaf(id: Int, top: Float) = id to LeafTrack(id, Box(0.4f, top, 0.6f, top + 0.2f), 0.9f, 0L)

    private fun point(id: Int, height: Float) =
        id to LeafTrack(id, Box(0.4f, 0.4f, 0.6f, 0.6f), 0.9f, 0L, ArWorldPoint(0f, height, -1f))

    @Test
    fun onePictureIsPutTogetherFromTheCameraMoves() {
        flat.update(null, mapOf(leaf(1, 0.1f)))
        // The camera went down the plant, so the picture moved up.
        flat.update(FrameShift(dy = -0.3f), mapOf(leaf(2, 0.1f)))
        flat.update(FrameShift(dy = -0.3f), mapOf(leaf(3, 0.1f)))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), flat.bands(all))
        assertEquals(mapOf(1 to 0, 3 to 2), flat.bands(setOf(1, 3)))
    }

    @Test
    fun leavesSideBySideHaveNoThird() {
        flat.update(null, mapOf(leaf(1, 0.30f), leaf(2, 0.35f), leaf(3, 0.45f)))
        assertTrue(flat.bands(all).isEmpty())
        assertTrue(flat.bands(emptySet()).isEmpty())
    }

    @Test
    fun aZoomChangesNoLeafsPlace() {
        flat.update(null, mapOf(leaf(1, 0.1f), leaf(2, 0.4f), leaf(3, 0.7f)))
        flat.update(FrameShift(scale = 2f), mapOf(2 to LeafTrack(2, Box(0.3f, 0.3f, 0.7f, 0.7f), 0.9f, 0L)))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), flat.bands(all))
    }

    @Test
    fun aKnownLeafSaysWhereTheCameraIsAfterAnUnknownMove() {
        flat.update(null, mapOf(leaf(1, 0.1f), leaf(2, 0.4f)))
        flat.update(null, mapOf(leaf(2, 0.1f), leaf(3, 0.4f)))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), flat.bands(all))
    }

    @Test
    fun aPictureThatMissesMostLeavesPlacesNone() {
        flat.update(null, mapOf(leaf(1, 0.1f), leaf(2, 0.6f)))
        flat.update(null, emptyMap())
        flat.update(still, mapOf(leaf(3, 0.1f)))
        // Two of three leaves are in one picture. The third stays without a place.
        assertEquals(mapOf(1 to 0, 2 to 2), flat.bands(all))
        assertTrue(flat.bands(setOf(1, 2, 3, 4)).isEmpty())
    }

    @Test
    fun inSpaceTheHeightCountsAndNotThePlaceOnScreen() {
        space.update(null, mapOf(point(1, 0.9f), point(2, 0.5f), point(3, 0.1f)))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), space.bands(all))
        // Less than a hand's width apart.
        assertTrue(LeafHeights(ar = true).apply { update(null, mapOf(point(1, 0.10f), point(2, 0.12f))) }.bands(setOf(1, 2)).isEmpty())
    }

    @Test
    fun oneWrongDepthReadingDoesNotMoveALeaf() {
        space.update(null, mapOf(point(1, 0.9f), point(2, 0.5f), point(3, 0.1f)))
        // The point behind a thin leaf was on the floor.
        space.update(null, mapOf(point(1, -0.6f)))
        space.update(null, mapOf(point(1, 0.91f)))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), space.bands(all))
    }

    @Test
    fun withoutDepthForMostLeavesThereIsNoOrder() {
        space.update(null, mapOf(point(1, 0.9f), leaf(2, 0.1f), leaf(3, 0.7f)))
        assertTrue(space.bands(all).isEmpty())
    }
}
