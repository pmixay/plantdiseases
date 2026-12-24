package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.BlurGate
import com.plantdiseases.app.util.PilResize
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The phone must see the blur the server sees, or noise from the sensor passes for sharpness. */
class QualityViewTest {
    @Serializable
    private class Crops(val crops: List<Crop>)

    @Serializable
    private class Crop(
        val name: String,
        val width: Int,
        val height: Int,
        val pattern: String,
        val period: Int,
        val low: Int,
        val high: Int,
        val noise: Int,
        val seed: Int,
        @SerialName("server_variance") val serverVariance: Double,
    ) {
        fun pixels(): IntArray {
            var state = seed.toLong()
            return IntArray(width * height) { i ->
                var gray = clean(i % width, i / width)
                if (noise > 0) {
                    state = (state * 1_103_515_245L + 12_345L) and 0x7fffffffL
                    gray += ((state shr 16) % (2 * noise + 1)).toInt() - noise
                }
                (0xff shl 24) or gray.coerceIn(0, 255) * 0x010101
            }
        }

        private fun clean(x: Int, y: Int): Int {
            if (pattern == "checker") return if ((x / period + y / period) % 2 == 0) low else high
            val phase = (x + y) % period
            return low + (high - low) * minOf(phase, period - phase) * 2 / period
        }
    }

    private fun view(pixels: IntArray, width: Int, height: Int) = QualityView.of(width, height) { y, into ->
        pixels.copyInto(into, 0, y * width, (y + 1) * width)
    }

    private fun QualityView.variance() = LiveFrameAnalyzer.variance(pixels, width, height, IntArray(320 * 320))

    @Test
    fun blurAgreesWithTheServerOnNoisySharpAndBlurredCrops() {
        val text = checkNotNull(javaClass.getResourceAsStream("/live_blur.json")).bufferedReader().use { it.readText() }
        val crops = Json { ignoreUnknownKeys = true }.decodeFromString<Crops>(text).crops
        assertTrue(crops.any { it.serverVariance < BlurGate.VARIANCE_LAPLACIAN_FLOOR && it.noise > 0 })
        for (crop in crops) {
            val phone = view(crop.pixels(), crop.width, crop.height).variance()
            val floor = BlurGate.VARIANCE_LAPLACIAN_FLOOR
            assertEquals(crop.name, crop.serverVariance >= floor, phone >= floor)
            assertEquals(crop.name, crop.serverVariance, phone, crop.serverVariance * 0.15)
        }
    }

    @Test
    fun aLargeCropShrinksAsPillowDoesAndASmallOneKeepsItsPixels() {
        val pixels = IntArray(901 * 673) { (0xff shl 24) or (it % 251) * 0x010101 }
        val shrunk = view(pixels, 901, 673)
        assertEquals(320 to 239, shrunk.width to shrunk.height)
        assertArrayEquals(PilResize.resize(pixels, 901, 673, 320, 239), shrunk.pixels)
        val small = pixels.copyOf(300 * 40)
        val kept = view(small, 300, 40)
        assertEquals(300 to 40, kept.width to kept.height)
        assertArrayEquals(small, kept.pixels)
    }

    @Test
    fun exposureIsTheMeanLumaOfTheCrop() {
        val half = IntArray(40 * 20) { if (it % 40 < 20) 0xff000000.toInt() else 0xffffffff.toInt() }
        assertEquals(0.5f, view(half, 40, 20).exposure, 0.005f)
        assertEquals(1f, view(IntArray(500 * 400) { -1 }, 500, 400).exposure, 0.005f)
    }
}
