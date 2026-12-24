package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LeafMemoryTest {
    private val memory = LeafMemory<String>()
    private val box = Box(0.4f, 0.4f, 0.6f, 0.6f)

    private fun track(box: Box, world: ArWorldPoint? = null) = LeafTrack(7, box, 1f, 0L, world)

    @Test
    fun aLeafIsFoundWhereTheCameraMovedIt() {
        memory.seen("a", track(box), 0L)
        memory.carry(FrameShift(dx = 0.3f), 100L)
        assertNull(memory.find(track(box), emptySet()))
        val moved = track(box.shifted(0.3f, 0f))
        assertEquals("a", memory.find(moved, emptySet()))
        assertNull(memory.find(moved, setOf("a")))
        assertNull(memory.find(track(Box(0.7f, 0.4f, 0.8f, 0.5f)), emptySet()))
    }

    @Test
    fun anUnknownMoveOrALongTimeMakesThePlaceUnknown() {
        memory.seen("a", track(box), 0L)
        memory.carry(null, 100L)
        assertNull(memory.find(track(box), emptySet()))
        memory.seen("a", track(box), 200L)
        memory.carry(FrameShift(), 10_199L)
        assertEquals("a", memory.find(track(box), emptySet()))
        memory.carry(FrameShift(), 10_200L)
        assertNull(memory.find(track(box), emptySet()))
    }

    @Test
    fun pointsInSpaceDecideWhenBothAreKnown() {
        memory.seen("a", track(box, ArWorldPoint(0f, 0f, 1f)), 0L)
        memory.looks("a", 0L)
        val near = ArWorldPoint(0.03f, 0f, 1f)
        val far = ArWorldPoint(0.2f, 0f, 1f)
        assertEquals("a", memory.find(track(Box(0f, 0f, 0.1f, 0.1f), near), emptySet()))
        assertNull(memory.find(track(box, far), emptySet()))
        assertNull(memory.lookalike(0L, far, emptySet()))
        assertEquals("a", memory.lookalike(0L, null, emptySet()))
    }

    @Test
    fun onlyAnAlmostEqualPictureIsTheSameLeaf() {
        memory.seen("a", track(box), 0L)
        assertNull(memory.lookalike(0L, null, emptySet()))
        memory.looks("a", 0L)
        assertEquals("a", memory.lookalike(0x3fL, null, emptySet()))
        assertNull(memory.lookalike(0x7fL, null, emptySet()))
        assertNull(memory.lookalike(0L, null, setOf("a")))
        assertNull(memory.lookalike(null, null, emptySet()))
    }
}
