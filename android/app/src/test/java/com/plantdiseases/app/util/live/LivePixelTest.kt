package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.util.BlurGate
import com.plantdiseases.app.util.PilResize
import java.nio.ByteBuffer
import kotlin.random.Random
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LivePixelTest {
    @Test
    fun plannedResizeMatchesOriginalOnStridedRandomCropsAndRepeatedCalls() {
        val random = Random(389)
        repeat(40) { trial ->
            val w = random.nextInt(1, 140)
            val h = random.nextInt(1, 140)
            val outWidth = if (trial % 3 == 0) w else random.nextInt(1, 120)
            val outHeight = if (trial % 5 == 0) h else random.nextInt(1, 120)
            val plan = PilResize.Plan(w, h, outWidth, outHeight)
            val stride = w + 9
            val start = stride + 4
            var previous: IntArray? = null
            repeat(3) {
                val pixels = IntArray(stride * (h + 2)) { random.nextInt() }
                val expected = PilResize.resize(w, h, outWidth, outHeight) { y, row ->
                    pixels.copyInto(row, 0, start + y * stride, start + y * stride + w)
                }
                val actual = plan.resize(pixels, stride, start)
                assertArrayEquals(expected, actual)
                if (previous != null) assertSame(previous, actual)
                previous = actual
            }
        }
    }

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

    @Test
    fun cameraXSpecifiesRgbaCropBeforeRotationAndLeavesThePlanePositionAlone() {
        val bytes = ByteBuffer.allocate(64)
        bytes.position(1)
        for (i in 0..5) {
            val start = 1 + (1 + i / 3) * 20 + (1 + i % 3) * 4
            bytes.put(start, (i + 1).toByte())
            bytes.put(start + 1, 7.toByte())
            bytes.put(start + 2, 9.toByte())
        }
        val converter = UprightRgba()
        for ((degrees, order) in rotations) {
            val pixels = converter.convert(bytes, 20, 1, 1, 3, 2, degrees)
            assertArrayEquals(order.map { 0xff000709.toInt() or ((it + 1) shl 16) }.toIntArray(), pixels)
            assertEquals(1, bytes.position())
        }
    }

    @Test
    fun fusedYuvMatchesScalarIncludingOddWidthPaddedRowsAndChromaStride() {
        val converter = UprightYuv()
        val y = byteArrayOf(0, 60, 80, 90, 0, 100, 110, 120)
        val colors = IntArray(6) { i ->
            yuvToArgb(y[1 + i + i / 3].toInt(), if (i % 3 == 2) 159 else 90, 141)
        }
        for ((degrees, order) in rotations) {
            val luma = ByteBuffer.wrap(y)
            luma.position(1)
            converter.y.bind(luma, 4, 1, 3)
            converter.u.bind(ByteBuffer.wrap(byteArrayOf(90, 0, 159.toByte())), 4, 2, 2)
            converter.v.bind(ByteBuffer.wrap(byteArrayOf(141.toByte(), 141.toByte())), 2, 1, 2)
            val pixels = converter.convert(3, 2, degrees)
            assertArrayEquals(order.map { colors[it] }.toIntArray(), pixels)
            converter.y.release()
            converter.u.release()
            converter.v.release()
        }
    }

    private fun yuvToArgb(y: Int, u: Int, v: Int): Int {
        val c = (y - 16).coerceAtLeast(0)
        val d = u - 128
        val e = v - 128
        val red = ((298 * c + 409 * e + 128) shr 8).coerceIn(0, 255)
        val green = ((298 * c - 100 * d - 208 * e + 128) shr 8).coerceIn(0, 255)
        val blue = ((298 * c + 516 * d + 128) shr 8).coerceIn(0, 255)
        return (0xff shl 24) or (red shl 16) or (green shl 8) or blue
    }

    private val rotations = mapOf(
        0 to listOf(0, 1, 2, 3, 4, 5),
        90 to listOf(3, 0, 4, 1, 5, 2),
        180 to listOf(5, 4, 3, 2, 1, 0),
        270 to listOf(2, 5, 1, 4, 0, 3),
    )
}
