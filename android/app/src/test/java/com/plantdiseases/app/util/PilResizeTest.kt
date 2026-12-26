package com.plantdiseases.app.util

import com.google.common.truth.Truth.assertThat
import org.junit.Test
import java.security.MessageDigest

/**
 * Pins [PilResize] to Pillow's `Image.resize(size, Image.BILINEAR)`, the resize
 * the Aqua student was trained and evaluated with. The references are the
 * SHA-256 of the output's RGB bytes in row order, computed with Pillow 13;
 * `server/tests/test_aqua_resize_parity.py` asserts the same digests with
 * Pillow itself, so a change on either side fails one of the two suites.
 *
 * Fixture: W x H RGB, pixel (x, y) = ((7x + 3y) % 256, (x*x + y) % 256, (x*y) % 256),
 * the same formula as `BlurGateTest`.
 */
class PilResizeTest {

    private companion object {
        const val OPAQUE = 0xFF shl 24
        const val BYTE = 256
        const val MASK = 0xFF
    }

    private fun fixture(width: Int, height: Int): IntArray {
        val out = IntArray(width * height)
        for (y in 0 until height) {
            for (x in 0 until width) {
                val r = (x * 7 + y * 3) % BYTE
                val g = (x * x + y) % BYTE
                val b = (x * y) % BYTE
                out[y * width + x] = OPAQUE or (r shl 16) or (g shl 8) or b
            }
        }
        return out
    }

    private fun rgbSha256(argb: IntArray): String {
        val bytes = ByteArray(argb.size * 3)
        for (i in argb.indices) {
            bytes[i * 3] = ((argb[i] shr 16) and MASK).toByte()
            bytes[i * 3 + 1] = ((argb[i] shr 8) and MASK).toByte()
            bytes[i * 3 + 2] = (argb[i] and MASK).toByte()
        }
        return MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    }

    private fun digest(width: Int, height: Int, outWidth: Int, outHeight: Int): String =
        rgbSha256(PilResize.resize(fixture(width, height), width, height, outWidth, outHeight))

    @Test
    fun downscale_matchesPillowBytes() {
        assertThat(digest(96, 64, 29, 19))
            .isEqualTo("6b02581ea650f13e2739e053093ffb27f85f30e9052d12e9905f486a9234cd54")
    }

    @Test
    fun verticalFirstDownscale_matchesPillowBytes() {
        // Height shrinks by more than twice the width: Pillow runs the vertical pass first.
        assertThat(digest(64, 96, 40, 21))
            .isEqualTo("270f5859fc676468a108507b0c4d14d6e06e37a3784ea83a3e6b5e58994aa5bc")
        assertThat(digest(96, 64, 96, 23))
            .isEqualTo("f5fec8f764ddcb114ae9b5485adc414577f86bf6c2c75b5fb81720c2a7ea2d9c")
    }

    @Test
    fun upscale_matchesPillowBytes() {
        assertThat(digest(96, 64, 131, 87))
            .isEqualTo("82b27f1bef798eb2c4782fbe46d6bff4b2c1d9eae9187d61a634a97f6182be93")
    }

    @Test
    fun sameSize_isAnOpaqueCopy() {
        val source = fixture(17, 9)
        assertThat(PilResize.resize(source, 17, 9, 17, 9)).isEqualTo(source)
    }

    @Test
    fun shrinkingFineTexture_averagesInsteadOfAliasing() {
        // A one-pixel checkerboard has no detail that survives a 10x shrink:
        // Pillow (and the model's training view) turns it flat grey. A
        // four-tap bilinear sample would keep stray black and white pixels.
        val size = 100
        val board = IntArray(size * size) { i ->
            if ((i % size + i / size) % 2 == 1) OPAQUE or 0xFFFFFF else OPAQUE
        }
        val out = PilResize.resize(board, size, size, 10, 10)
        assertThat(out.map { it and MASK }.toSet()).containsExactly(127, 128)
    }

    @Test
    fun rowSourceIsReadWithinBounds() {
        val width = 40
        val height = 30
        val source = fixture(width, height)
        val seen = mutableSetOf<Int>()
        val out = PilResize.resize(width, height, 13, 7) { y, into ->
            seen += y
            System.arraycopy(source, y * width, into, 0, width)
        }
        assertThat(out.size).isEqualTo(13 * 7)
        assertThat(seen.all { it in 0 until height }).isTrue()
    }
}
