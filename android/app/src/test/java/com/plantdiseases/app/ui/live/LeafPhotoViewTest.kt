package com.plantdiseases.app.ui.live

import org.junit.Assert.assertEquals
import org.junit.Test

class LeafPhotoViewTest {
    @Test
    fun theLeafStaysInSightWithoutAGapAtTheEdge() {
        // A leaf in the middle, near each end, and a photo that fits exactly.
        assertEquals(-50f, cropOffset(visible = 100f, full = 200f, center = 0.5f), 0f)
        assertEquals(0f, cropOffset(visible = 100f, full = 200f, center = 0.1f), 0f)
        assertEquals(-100f, cropOffset(visible = 100f, full = 200f, center = 0.9f), 0f)
        assertEquals(0f, cropOffset(visible = 100f, full = 100f, center = 0.9f), 0f)
        // Rounding can make the scaled photo a hair smaller than the view.
        assertEquals(0f, cropOffset(visible = 100f, full = 99.99f, center = 0.9f), 0.1f)
    }
}
