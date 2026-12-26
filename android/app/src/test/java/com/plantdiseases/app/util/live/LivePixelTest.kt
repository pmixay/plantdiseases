package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.BlurGate
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Test

class LivePixelTest {
    @Test
    fun reusableBlurAndHashIgnoreTailsAndPreviousCrops() {
        val random = Random(12)
        val pixels = IntArray(320 * 320) { random.nextInt() }
        val gray = IntArray(pixels.size)
        val tiles = IntArray(72)
        val counts = IntArray(72)
        for ((w, h) in listOf(320 to 257, 17 to 12, 9 to 8, 2 to 9)) {
            assertEquals(BlurGate.laplacianVariance(pixels, w, h), LiveFrameAnalyzer.variance(pixels, w, h, gray), 0.0)
            if (w >= 9) {
                val expected = LiveFrameAnalyzer.differenceHash(pixels.copyOf(w * h), w, h)
                assertEquals(expected, LiveFrameAnalyzer.differenceHash(pixels, w, h, tiles, counts))
            }
        }
    }
}
