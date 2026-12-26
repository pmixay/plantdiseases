package com.plantdiseases.app.util.live

import android.app.Application
import android.graphics.Rect
import com.plantdiseases.app.util.BlurGate
import java.nio.ByteBuffer
import kotlin.math.roundToInt
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The phone must see the blur the server sees, or noise from the sensor passes for sharpness. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveBlurTest {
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
        /** The gray crop as a camera delivers it, in limited range. */
        fun luma(): YuvPlane {
            var state = seed.toLong()
            val bytes = ByteArray(width * height) { i ->
                var gray = clean(i % width, i / width)
                if (noise > 0) {
                    state = (state * 1_103_515_245L + 12_345L) and 0x7fffffffL
                    gray += ((state shr 16) % (2 * noise + 1)).toInt() - noise
                }
                (16 + gray.coerceIn(0, 255) * 219 / 255f).roundToInt().toByte()
            }
            return YuvPlane(ByteBuffer.wrap(bytes), width, 1)
        }

        private fun clean(x: Int, y: Int): Int {
            if (pattern == "checker") return if ((x / period + y / period) % 2 == 0) low else high
            val phase = (x + y) % period
            return low + (high - low) * minOf(phase, period - phase) * 2 / period
        }
    }

    private fun phoneVariance(crop: Crop): Double {
        val columns = (crop.width + 1) / 2
        val neutral = ByteArray(columns * ((crop.height + 1) / 2)) { 128.toByte() }
        fun colour() = YuvPlane(ByteBuffer.wrap(neutral), columns, 1)
        val frame = CameraFrame()
        frame.copy(YuvPlanes(crop.luma(), colour(), colour()), Rect(0, 0, crop.width, crop.height), 0, 0L)
        val scale = minOf(1f, BlurGate.DOWNSCALE_MAX_SIDE.toFloat() / maxOf(frame.width, frame.height))
        val width = (frame.width * scale).roundToInt()
        val height = (frame.height * scale).roundToInt()
        val pixels = IntArray(width * height)
        frame.scale(LeafTile(0, 0, frame.width, frame.height), width, height, pixels)
        return LiveFrameAnalyzer.variance(pixels, width, height, IntArray(pixels.size))
    }

    @Test
    fun blurAgreesWithTheServerOnNoisySharpAndBlurredCrops() {
        val text = checkNotNull(javaClass.getResourceAsStream("/live_blur.json")).bufferedReader().use { it.readText() }
        val crops = Json { ignoreUnknownKeys = true }.decodeFromString<Crops>(text).crops
        val floor = BlurGate.VARIANCE_LAPLACIAN_FLOOR
        assertTrue(crops.any { it.serverVariance < floor && it.noise > 0 })
        for (crop in crops) {
            val phone = phoneVariance(crop)
            assertEquals(crop.name, crop.serverVariance >= floor, phone >= floor)
            // The limited range of the camera adds a little noise of its own to a smooth picture.
            assertEquals(crop.name, crop.serverVariance, phone, maxOf(3.0, crop.serverVariance * 0.15))
        }
    }
}
