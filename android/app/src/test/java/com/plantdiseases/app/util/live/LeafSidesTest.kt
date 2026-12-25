package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LeafSidesTest {
    private val sides = LeafSides(3)

    private fun pose(degrees: Float) = LeafPose(degrees, 1f, leafRelative = true)

    private fun view(degrees: Float?, rank: Float = 1.5f, hash: Long = 0L, size: Int = 240) =
        LeafSides.View(rank, degrees?.let(::pose), hash, size)

    private fun photo(id: Int) = LeafPhoto(byteArrayOf(id.toByte()), Box(0.1f, 0.1f, 0.9f, 0.9f), 800, 600)

    private fun take(id: Int, view: LeafSides.View) = sides.put(view, id.toLong(), photo(id))

    private fun kept(best: Long? = null) = sides.others(best).map { it.jpeg.single().toInt() }

    @Test
    fun threePhotosAreFromThreeSides() {
        take(1, view(0f))
        assertFalse(sides.turned(pose(14f)))
        assertFalse(sides.wants(view(14f)))
        assertTrue(sides.turned(pose(16f)))
        assertTrue(sides.wants(view(16f, rank = 0.2f)))
        take(2, view(16f, rank = 0.2f))
        // Between the two it would only bring them closer together.
        assertFalse(sides.wants(view(8f, rank = 3f)))
        assertFalse(sides.turned(pose(-10f)))
        take(3, view(-20f, rank = 1.6f))
        assertEquals(0, sides.missing)
        assertFalse(sides.wants(view(60f)))
        assertEquals(listOf(3, 1, 2), kept())
        assertEquals(listOf(3, 2), kept(best = 1L))
    }

    @Test
    fun aClearlyBetterPhotoOfTheSameSideReplacesTheOldOne() {
        take(1, view(0f))
        take(2, view(30f))
        assertFalse(sides.wants(view(5f, rank = 1.55f)))
        assertTrue(sides.wants(view(5f, rank = 1.65f)))
        take(3, view(5f, rank = 1.65f))
        assertEquals(2, sides.count)
        assertEquals(listOf(3, 2), kept())
    }

    @Test
    fun theBestPhotoFindsAPlaceAlsoWhenAllSidesAreTaken() {
        take(1, view(0f, rank = 1.2f))
        take(2, view(30f, rank = 1.1f))
        take(3, view(60f, rank = 1.3f))
        take(4, view(90f, rank = 1.6f))
        assertEquals(listOf(4, 3, 1), kept())
        sides.clear()
        assertEquals(3, sides.missing)
    }

    @Test
    fun withoutADirectionThePictureAndItsSizeHaveToChange() {
        take(1, view(null))
        assertFalse(sides.turned(null))
        assertFalse(sides.turned(pose(90f)))
        assertFalse(sides.wants(view(null, hash = -1L)))
        assertFalse(sides.wants(view(null, size = 320)))
        assertTrue(sides.wants(view(null, hash = 0x3ffL, size = 320)))
        // A direction from the plant's centre says nothing about one from the leaf.
        val around = LeafSides.View(1.5f, LeafPose(90f, 1f), 0L, 240)
        take(2, view(40f, hash = 0x3ffL, size = 320))
        assertFalse(sides.wants(around))
    }

    @Test
    fun aLeafTurnedByHandShowsAnotherSideToo() {
        take(1, view(0f))
        assertFalse(sides.wants(view(0f, hash = 0xfffffL)))
        assertTrue(sides.wants(view(0f, hash = 0xffffffL)))
    }
}
