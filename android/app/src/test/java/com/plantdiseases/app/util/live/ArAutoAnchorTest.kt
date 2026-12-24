package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class ArAutoAnchorTest {
    private val anchor = ArAutoAnchor()
    private val leaves = listOf(
        Box(0f, 0f, 0.2f, 0.2f),
        Box(0.4f, 0.5f, 0.6f, 0.7f),
        Box(0.8f, 0.8f, 1f, 1f),
    )

    @Test
    fun aimsAtTheLeafInTheMiddleAndThenAtTheFrameCentre() {
        val first = checkNotNull(anchor.point(0, tracking = true, anchored = false, leaves = leaves))
        assertEquals(0.5f, first.x, 0.001f)
        assertEquals(0.6f, first.y, 0.001f)
        assertNull(anchor.point(499, tracking = true, anchored = false, leaves = leaves))
        assertEquals(AnchorPoint(0.5f, 0.5f), anchor.point(500, tracking = true, anchored = false, leaves = leaves))
        assertEquals(first, anchor.point(1_000, tracking = true, anchored = false, leaves = leaves))
    }

    @Test
    fun waitsForTrackingAndALeafAndStopsOnceAnchored() {
        assertNull(anchor.point(0, tracking = false, anchored = false, leaves = leaves))
        assertNull(anchor.point(0, tracking = true, anchored = false, leaves = emptyList()))
        val first = anchor.point(0, tracking = true, anchored = false, leaves = leaves)
        assertNotNull(first)
        assertNull(anchor.point(600, tracking = true, anchored = true, leaves = leaves))
        // A lost anchor is searched for again, at the leaves first.
        assertEquals(first, anchor.point(700, tracking = true, anchored = false, leaves = leaves))
    }
}
