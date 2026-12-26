package com.plantdiseases.app.util.live

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LeafTilesTest {
    private val halves = LeafTiles(900, 450)
    private val square = Box(0f, 0f, 1f, 1f)
    private val large = LeafDetection(Box(0.2f, 0.2f, 0.6f, 0.8f), 0.9f)
    private val small = LeafDetection(Box(0.2f, 0.2f, 0.25f, 0.3f), 0.9f)

    @Test
    fun aLongPictureHasTwoPartsAndAnyOtherHasFour() {
        assertEquals(listOf(LeafTile(0, 0, 500, 450), LeafTile(400, 0, 500, 450)), halves.parts)
        assertEquals(listOf(LeafTile(0, 0, 450, 500), LeafTile(0, 400, 450, 500)), LeafTiles(450, 900).parts)
        assertEquals(LeafTile(400, 267, 500, 333), LeafTiles(900, 600).parts.last())
        assertEquals(4, LeafTiles(900, 600).parts.size)
    }

    @Test
    fun partsOverlapAndReachTheEdgesOfOddSizes() {
        val odd = LeafTiles(901, 601)
        val mapped = odd.parts.last().project(square, odd.frame)
        assertEquals(1f, mapped.right, 0f)
        assertEquals(1f, mapped.bottom, 0f)
        assertTrue(mapped.left < 0.5f && mapped.top < 0.5f)
        assertFalse(odd.parts.first().truncated(Box(0f, 0f, 0.3f, 0.3f), odd.frame))
        assertTrue(odd.parts.first().truncated(Box(0.6f, 0.2f, 1f, 0.4f), odd.frame))
        assertTrue(odd.parts.first().truncated(Box(0.2f, 0.6f, 0.4f, 1f), odd.frame))
    }

    private fun TileRule.turns(count: Int, leaves: List<LeafDetection>, headroom: Float? = null, slow: Boolean = false) =
        List(count) { next(halves, leaves, headroom, slow) }

    @Test
    fun partsTakeTurnsAndOnlyRunWhenTheyCanHelp() {
        assertEquals(listOf(0, 1, 0, 1), TileRule().turns(4, listOf(large, small)))
        assertEquals(listOf(null, 0, null, 1), TileRule().turns(4, listOf(small), slow = true))
        assertEquals(listOf(null, 0, null, 1), TileRule().turns(4, emptyList()))
        assertEquals(1, TileRule().turns(8, listOf(large)).count { it != null })
        assertEquals(8, TileRule().turns(8, List(6) { large }).count { it != null })
    }

    @Test
    fun aHotPhoneRarelyRunsAPart() {
        assertEquals(4, TileRule().turns(12, listOf(small), headroom = 0.9f).count { it != null })
        assertEquals(2, TileRule().turns(12, listOf(small), headroom = 1f).count { it != null })
        assertNull(TileRule().turns(12, listOf(large), headroom = 1f).firstOrNull { it != null })
    }

    @Test
    fun aLeafCutByAPartCannotReplaceTheWholeOne() {
        val partial = LeafDetection(Box(0.7f, 0.2f, 1f, 0.4f), 0.95f)
        val full = LeafDetection(Box(350 / 900f, 90 / 450f, 510 / 900f, 180 / 450f), 0.7f)
        val part = TileLeaves(halves.parts.first(), listOf(partial, partial))
        assertTrue(halves.merge(emptyList(), listOf(part), 0.5f).isEmpty())
        assertEquals(listOf(full), halves.merge(listOf(full), listOf(part), 0.5f))
    }

    @Test
    fun aLeafInTwoPartsIsOneLeafWithTheBetterScore() {
        val left = LeafDetection(Box(410 / 500f, 0.2f, 490 / 500f, 0.4f), 0.9f)
        val right = LeafDetection(Box(10 / 500f, 0.2f, 90 / 500f, 0.4f), 0.8f)
        val parts = listOf(TileLeaves(halves.parts[0], listOf(left)), TileLeaves(halves.parts[1], listOf(right)))
        val merged = halves.merge(emptyList(), parts, 0.5f).single()
        assertEquals(0.9f, merged.score, 0f)
        assertEquals(410 / 900f, merged.box.left, 0.0001f)
        assertEquals(490 / 900f, merged.box.right, 0.0001f)
    }

    @Test
    fun mergedCapBoundsDrawingAndDenseTracksKeepIdsWhenRankReverses() {
        val many = (0 until 80).map {
            val x = it % 10 / 10f
            val y = it / 10 / 10f
            LeafDetection(Box(x, y, x + 0.05f, y + 0.05f), 0.8f)
        }
        val merged = halves.merge(many, emptyList(), 0.5f)
        assertEquals(LeafTiles.MAX_MERGED, merged.size)
        val tracker = LeafTracker()
        val before = tracker.update(merged, 0).associate { it.box to it.id }
        val after = tracker.update(merged.reversed(), 100).associate { it.box to it.id }
        assertEquals(before, after)
    }
}
