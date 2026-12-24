package com.plantdiseases.app.util.live

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Rect
import com.plantdiseases.app.util.PilResize
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class CameraFrameTest {
    /** Where the pixels of a 4 x 2 picture end up after each clockwise turn. */
    private val turns = mapOf(
        0 to listOf(0, 1, 2, 3, 4, 5, 6, 7),
        90 to listOf(4, 0, 5, 1, 6, 2, 7, 3),
        180 to listOf(7, 6, 5, 4, 3, 2, 1, 0),
        270 to listOf(3, 7, 2, 6, 1, 5, 0, 4),
    )
    private val frame = CameraFrame()

    /** As cameras deliver it: something in front, padded rows, and nothing behind the last sample. */
    private fun plane(width: Int, height: Int, step: Int = 1, padding: Int = 0, value: (Int, Int) -> Int): YuvPlane {
        val stride = width * step + padding
        val bytes = ByteBuffer.allocate(FRONT + stride * (height - 1) + (width - 1) * step + 1)
        for (y in 0 until height) {
            for (x in 0 until width) bytes.put(FRONT + y * stride + x * step, value(x, y).toByte())
        }
        bytes.position(FRONT)
        return YuvPlane(bytes, stride, step)
    }

    /** The conversion of the earlier builds, kept here to compare with. */
    private fun oldRgb(y: Int, u: Int, v: Int): Int {
        val c = (y - 16).coerceAtLeast(0)
        val d = u - 128
        val e = v - 128
        val red = ((298 * c + 409 * e + 128) shr 8).coerceIn(0, 255)
        val green = ((298 * c - 100 * d - 208 * e + 128) shr 8).coerceIn(0, 255)
        val blue = ((298 * c + 516 * d + 128) shr 8).coerceIn(0, 255)
        return (0xff shl 24) or (red shl 16) or (green shl 8) or blue
    }

    private fun whole(image: LiveImage): IntArray {
        val pixels = IntArray(image.width * image.height)
        image.scale(LeafTile(0, 0, image.width, image.height), image.width, image.height, pixels)
        return pixels
    }

    @Test
    fun theConversionIsTheOneOfEarlierBuilds() {
        for (y in 0..255 step 5) {
            for (u in 0..255 step 15) {
                for (v in 0..255 step 15) assertEquals(oldRgb(y, u, v), Bt601.rgb(y, u, v))
            }
        }
    }

    @Test
    fun paddingInterleavedColoursCropsAndTurnsKeepEveryPixelInPlace() {
        for (step in 1..2) {
            val luma = plane(8, 6, padding = 5) { x, y -> 40 + x * 11 + y * 17 }
            val planes = YuvPlanes(luma, plane(4, 3, step, 3) { _, _ -> 90 }, plane(4, 3, step) { _, _ -> 141 })
            val expected = List(8) { oldRgb(40 + (2 + it % 4) * 11 + (4 + it / 4) * 17, 90, 141) }
            for ((degrees, order) in turns) {
                frame.copy(planes, Rect(2, 4, 6, 6), degrees, 7L)
                assertArrayEquals(order.map { expected[it] }.toIntArray(), whole(frame))
                assertEquals(if (degrees % 180 == 0) 4 else 2, frame.width)
                assertEquals(FRONT, luma.bytes.position())
            }
        }
    }

    @Test
    fun aCropWithOddEdgesKeepsWholeColourSamples() {
        val planes = YuvPlanes(plane(8, 6) { _, _ -> 100 }, plane(4, 3) { x, _ -> 90 + x }, plane(4, 3) { _, _ -> 128 })
        frame.copy(planes, Rect(1, 1, 6, 5), 90, 7L)
        assertEquals(4, frame.width)
        assertEquals(6, frame.height)
    }

    @Test
    fun theDetectorSeesNearlyWhatFullSizeRgbGaveIt() {
        val width = 160
        val height = 120
        fun y(x: Int, y: Int) = (120 + 50 * sin(x * 0.21) * cos(y * 0.17) + (x * 7 + y * 13) % 23).toInt()
        fun u(x: Int, y: Int) = (110 + 25 * sin(x * 0.09 + y * 0.05)).toInt()
        fun v(x: Int, y: Int) = (125 + 20 * cos(x * 0.07 - y * 0.08)).toInt()
        val planes = YuvPlanes(
            plane(width, height, padding = 16, value = ::y),
            plane(width / 2, height / 2, 2, 16, ::u),
            plane(width / 2, height / 2, 2, 16, ::v),
        )
        val config = DetectorConfig(64, FloatArray(3), FloatArray(3) { 1f }, "test", 0.35f, 0.5f, 32)
        val old = DetectorInput(config)
        val tensor = DetectorTensor(config)
        for (degrees in listOf(0, 90)) {
            frame.copy(planes, Rect(0, 0, width, height), degrees, 0L)
            val upright = IntArray(width * height) { index ->
                val column = if (degrees == 0) index % width else index / height
                val row = if (degrees == 0) index / width else height - 1 - index % height
                oldRgb(y(column, row), u(column / 2, row / 2), v(column / 2, row / 2))
            }
            for (part in listOf(LeafTile(0, 0, frame.width, frame.height), LeafTile(13, 7, 100, 110), LeafTile(40, 30, 50, 40))) {
                val box = DetectorMath.letterbox(part.width, part.height, 64)
                val resized = PilResize.resize(part.width, part.height, box.resizedWidth, box.resizedHeight) { row, line ->
                    val start = (part.y + row) * frame.width + part.x
                    upright.copyInto(line, 0, start, start + part.width)
                }
                tensor.fill(frame, part)
                compare(old.write(resized, box), tensor.bytes)
            }
        }
    }

    private fun compare(expected: ByteBuffer, actual: ByteBuffer) {
        val before = expected.asFloatBuffer()
        val after = actual.asFloatBuffer()
        assertEquals(before.remaining(), after.remaining())
        var sum = 0f
        var worst = 0f
        for (i in 0 until before.remaining()) {
            val difference = abs(before[i] - after[i]) * 255f
            sum += difference
            worst = max(worst, difference)
        }
        val mean = sum / before.remaining()
        assertTrue("mean $mean, worst $worst grey levels", mean < 1f && worst < 9f)
    }

    @Test
    fun aStillIsTurnedLikeAVideoImage() {
        val colors = IntArray(8) { (0xff shl 24) or (it * 30 shl 16) or (it * 7 shl 8) or 200 }
        for ((degrees, order) in turns) {
            StillImage(Bitmap.createBitmap(colors, 4, 2, Bitmap.Config.ARGB_8888), degrees).use { still ->
                assertArrayEquals(order.map { colors[it] }.toIntArray(), whole(still))
            }
        }
    }

    private companion object {
        const val FRONT = 3
    }
}
