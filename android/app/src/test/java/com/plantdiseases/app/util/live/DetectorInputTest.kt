package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.PilResize
import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

/** The Python fixture in test_live_resize_parity.py uses the serving detector's actual letterbox. */
class DetectorInputTest {
    @Test
    fun portraitAndLandscapeMatchPillowIncludingPaddingAndNormalizedRgb() {
        checkTensor(321, 503, 320, "a74f78011e33c3122a140bdfc48fa4ef3e698f07bd5b20f0b672563c97bfc011")
        checkTensor(751, 577, 640, "991a8d9b40bd7e4d5893ad11472ad872b45c6259d708f7094070ed3cde371e46")
    }

    private fun checkTensor(width: Int, height: Int, size: Int, expected: String) {
        val box = DetectorMath.letterbox(width, height, size)
        val pixels = IntArray(width * height) { index ->
            val x = index % width
            val y = index / width
            val r = (x * 17 + y * 3) % 256
            val g = (x * x + y * 5) % 256
            val b = (x * y + 7) % 256
            (0xff shl 24) or (r shl 16) or (g shl 8) or b
        }
        val resized = PilResize.resize(pixels, width, height, box.resizedWidth, box.resizedHeight)
        val input = DetectorInput(
            DetectorConfig(size, FloatArray(3), FloatArray(3) { 1f }, "boxes_cxcywh_score_pixels", 0.35f, 0.5f, 32),
        )
        val bytes = input.write(resized, box)
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(bytes)
        assertEquals(expected, digest.digest().joinToString("") { "%02x".format(it) })
        assertSame(bytes, input.write(resized, box))
        assertEquals(size * size * 12, bytes.remaining())
    }

    @Test
    fun aChangedShapeLeavesNothingOfTheLastPictureInThePadding() {
        val config = DetectorConfig(32, FloatArray(3), FloatArray(3) { 1f }, "boxes_cxcywh_score_pixels", 0.35f, 0.5f, 32)
        val reused = DetectorInput(config)
        for ((width, height) in listOf(40 to 80, 80 to 40, 30 to 80, 64 to 64, 40 to 80)) {
            val box = DetectorMath.letterbox(width, height, 32)
            val pixels = IntArray(box.resizedWidth * box.resizedHeight) { it * 7919 }
            assertEquals(DetectorInput(config).write(pixels, box), reused.write(pixels, box))
        }
    }
}
