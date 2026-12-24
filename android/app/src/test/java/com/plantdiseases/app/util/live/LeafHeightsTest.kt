package com.plantdiseases.app.util.live

import kotlin.math.cos
import kotlin.math.sin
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

    /** Six flat leaves on one level, three of them 20 cm behind the others, seen from half a metre away. */
    private fun fromAbove(pitch: Float) = (0 until 6).associateWith { id ->
        val behind = if (id < 3) -0.1f else 0.1f
        val zoom = 1.2f / (0.5f + behind * cos(pitch))
        val x = 0.5f + (id % 3 - 1) * 0.1f * zoom
        val y = 0.5f - behind * sin(pitch) * zoom
        val half = 0.03f * zoom
        LeafTrack(id, Box(x - half, y - half * sin(pitch), x + half, y + half * sin(pitch)), 0.9f, 0L)
    }

    @Test
    fun leavesOnOneLevelSeenFromAboveHaveNoThird() {
        for (degrees in listOf(5, 10, 15, 20, 30, 45, 60, 90)) {
            val pitch = Math.toRadians(degrees.toDouble()).toFloat()
            val leaves = fromAbove(pitch)
            // Up to 15 degrees the leaves are too close together in the picture. From higher up it alone
            // takes the near ones for the lower ones.
            val picture = LeafHeights(ar = false).apply { update(null, leaves) }
            val wrong = if (degrees > 15) leaves.mapValues { if (it.key < 3) 2 else 0 } else emptyMap()
            assertEquals("$degrees", wrong, picture.bands(leaves.keys))

            val tilt = PhoneTilt().apply { add(0f, 9.8f * cos(pitch), 9.8f * sin(pitch), 0L) }
            val seen = LeafHeights(ar = false).apply { update(null, leaves, tilt.upright(0L)) }
            assertTrue("$degrees", seen.bands(leaves.keys).isEmpty())
        }
    }

    @Test
    fun aWideLeafIsMeasuredInTheUnitOfTheHeight() {
        val wide = listOf(0.1f, 0.3f, 0.6f).withIndex().associate { (index, top) ->
            leaf(index + 1, top).let { (id, track) -> id to track.copy(box = Box(0.1f, top, 0.9f, top + 0.05f)) }
        }
        // In a 3:4 picture each is longer than the way from the first to the last one, in a narrower one it is not.
        assertTrue(LeafHeights(ar = false).apply { update(null, wide, aspect = 0.75f) }.bands(all).isEmpty())
        val narrow = LeafHeights(ar = false).apply { update(null, wide, aspect = 0.5f) }
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), narrow.bands(all))
    }

    @Test
    fun theCameraIsFollowedThroughAnImageThatPlacesNoLeaf() {
        flat.update(null, mapOf(leaf(1, 0.1f)))
        flat.update(FrameShift(dy = -0.3f), mapOf(leaf(1, 0.5f), leaf(2, 0.1f)), upright = false)
        flat.update(FrameShift(dy = -0.3f), mapOf(leaf(3, 0.1f)))
        // Leaf 1 keeps its place, leaf 2 has none, and two of three are enough.
        assertEquals(mapOf(1 to 0, 3 to 2), flat.bands(all))
        assertTrue(flat.bands(setOf(1, 2, 3, 4)).isEmpty())
        flat.update(FrameShift(dy = 0.3f), mapOf(leaf(2, 0.1f)))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), flat.bands(all))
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
