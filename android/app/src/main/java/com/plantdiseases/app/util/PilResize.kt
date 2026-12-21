package com.plantdiseases.app.util

import kotlin.math.abs
import kotlin.math.ceil

/**
 * Pillow's 8-bit BILINEAR resize, `Image.resize(size, Image.BILINEAR)`, ported
 * from `src/libImaging/Resample.c` (Pillow 13): the same triangle filter
 * widened by the downscale factor, the same 22-bit fixed-point weights and
 * rounding, the same two passes with a `uint8` image between them, and the same
 * rule for which pass runs first.
 *
 * This is the resize the Aqua student was trained, calibrated and evaluated
 * with: the notebook's `T.Resize` runs on PIL images. Android's
 * `Bitmap.createScaledBitmap(..., filter = true)` is a different operation: it
 * samples four source pixels around each destination pixel and skips the rest,
 * so shrinking a 1000 to 2000 px decode to the 235 px model view in one step
 * aliases leaf texture into noise. On the bundle's own student that changed
 * the top-1 class on 3 to 4 of 20 photos and moved the class distribution by
 * 0.11 to 0.17 total variation on average (2026-12-18, `docs/ROADMAP.md`).
 *
 * Pixels are packed ARGB (`Bitmap.getPixels`); the output is opaque RGB.
 * `PilResizeTest` pins the output on a synthetic fixture to Pillow's bytes, and
 * `server/tests/test_aqua_resize_parity.py` pins Pillow to the same bytes.
 */
object PilResize {
    /** Reads source row [y] (all `width` pixels, packed ARGB) into `into`. */
    fun interface RowSource {
        fun read(y: Int, into: IntArray)
    }

    // Resample.c: PRECISION_BITS = 32 - 8 - 2.
    private const val PRECISION_BITS = 22
    private const val ONE = 1 shl PRECISION_BITS
    private const val HALF = 1 shl (PRECISION_BITS - 1)
    private const val CLIP_MAX = ONE shl 8
    private const val CHANNEL_MAX = 255
    private const val CHANNEL_MASK = 0xFF
    private const val RED_SHIFT = 16
    private const val GREEN_SHIFT = 8
    private const val OPAQUE = 0xFF shl 24

    /** Resize the row-major [argb] image ([width] x [height]). */
    fun resize(argb: IntArray, width: Int, height: Int, outWidth: Int, outHeight: Int): IntArray {
        require(argb.size >= width * height) { "pixel buffer smaller than width*height" }
        return resize(width, height, outWidth, outHeight) { y, into ->
            System.arraycopy(argb, y * width, into, 0, width)
        }
    }

    /**
     * Resize a [width] x [height] image read row by row from [source] to
     * [outWidth] x [outHeight]. Only one source row is held at a time, so a
     * large decode is never copied whole.
     */
    fun resize(width: Int, height: Int, outWidth: Int, outHeight: Int, source: RowSource): IntArray {
        require(width > 0 && height > 0 && outWidth > 0 && outHeight > 0) { "sizes must be positive" }
        val needHorizontal = outWidth != width
        val needVertical = outHeight != height
        // Resample.c: "If height is being scaled down more than twice the amount
        // the width is, run the vertical pass first".
        val shrink = height - outHeight
        val horizontalFirst = !(shrink > 0 && shrink > (width - outWidth) * 2)
        val row = IntArray(width)
        return if (horizontalFirst) {
            val rows = IntArray(outWidth * height)
            if (needHorizontal) {
                val kernel = Kernel.of(width, outWidth)
                for (y in 0 until height) {
                    source.read(y, row)
                    horizontalRow(row, kernel, rows, y * outWidth)
                }
            } else {
                for (y in 0 until height) {
                    source.read(y, row)
                    System.arraycopy(row, 0, rows, y * width, width)
                }
            }
            if (needVertical) {
                val horizontal = RowSource { y, into -> System.arraycopy(rows, y * outWidth, into, 0, outWidth) }
                vertical(horizontal, outWidth, height, outHeight)
            } else {
                rows
            }
        } else {
            val columns = vertical(source, width, height, outHeight)
            if (needHorizontal) {
                val kernel = Kernel.of(width, outWidth)
                val out = IntArray(outWidth * outHeight)
                for (y in 0 until outHeight) {
                    System.arraycopy(columns, y * width, row, 0, width)
                    horizontalRow(row, kernel, out, y * outWidth)
                }
                out
            } else {
                columns
            }
        }
    }

    /**
     * Fixed-geometry live path. One plan per frame or tile size, owned by the inference worker.
     * Read a strided region directly and return borrowed storage valid until the next call.
     * Keep the same pass order, including the byte rounding between passes.
     */
    internal class Plan(
        private val width: Int,
        private val height: Int,
        private val outWidth: Int,
        private val outHeight: Int,
    ) {
        private val horizontal = if (width == outWidth) null else Kernel.of(width, outWidth)
        private val vertical = if (height == outHeight) null else Kernel.of(height, outHeight)
        private val verticalFirst = height > outHeight && height - outHeight > (width - outWidth) * 2
        private val intermediate = when {
            horizontal == null || vertical == null -> IntArray(0)
            verticalFirst -> IntArray(width * outHeight)
            else -> IntArray(outWidth * height)
        }
        private val output = IntArray(outWidth * outHeight)
        private val columns = if (verticalFirst) width else outWidth
        private val red = IntArray(columns)
        private val green = IntArray(columns)
        private val blue = IntArray(columns)

        fun resize(source: IntArray, stride: Int, start: Int): IntArray {
            require(stride >= width && start >= 0 && start + (height - 1) * stride + width <= source.size)
            when {
                horizontal == null && vertical == null -> {
                    for (y in 0 until height) {
                        System.arraycopy(source, start + y * stride, output, y * width, width)
                    }
                }
                horizontal == null -> filterColumns(source, stride, start, output)
                vertical == null -> filterRows(source, stride, start, height, output)
                verticalFirst -> {
                    filterColumns(source, stride, start, intermediate)
                    filterRows(intermediate, width, 0, outHeight, output)
                }
                else -> {
                    filterRows(source, stride, start, height, intermediate)
                    filterColumns(intermediate, outWidth, 0, output)
                }
            }
            return output
        }

        private fun filterRows(source: IntArray, stride: Int, start: Int, rows: Int, into: IntArray) {
            val kernel = checkNotNull(horizontal)
            for (y in 0 until rows) horizontalRow(source, kernel, into, y * outWidth, start + y * stride)
        }

        private fun filterColumns(source: IntArray, stride: Int, start: Int, into: IntArray) {
            val kernel = checkNotNull(vertical)
            for (y in 0 until outHeight) {
                val first = start + kernel.bounds[2 * y] * stride
                red.fill(HALF)
                green.fill(HALF)
                blue.fill(HALF)
                for (tap in 0 until kernel.bounds[2 * y + 1]) {
                    val weight = kernel.weights[y * kernel.size + tap]
                    val row = first + tap * stride
                    for (x in 0 until columns) {
                        val pixel = source[row + x]
                        red[x] += ((pixel shr RED_SHIFT) and CHANNEL_MASK) * weight
                        green[x] += ((pixel shr GREEN_SHIFT) and CHANNEL_MASK) * weight
                        blue[x] += (pixel and CHANNEL_MASK) * weight
                    }
                }
                for (x in 0 until columns) into[y * columns + x] = pack(red[x], green[x], blue[x])
            }
        }
    }

    private fun horizontalRow(row: IntArray, kernel: Kernel, out: IntArray, offset: Int, start: Int = 0) {
        for (xx in 0 until kernel.outSize) {
            val min = kernel.bounds[xx * 2]
            val taps = kernel.bounds[xx * 2 + 1]
            val base = xx * kernel.size
            var r = HALF
            var g = HALF
            var b = HALF
            for (x in 0 until taps) {
                val pixel = row[start + min + x]
                val weight = kernel.weights[base + x]
                r += ((pixel shr RED_SHIFT) and CHANNEL_MASK) * weight
                g += ((pixel shr GREEN_SHIFT) and CHANNEL_MASK) * weight
                b += (pixel and CHANNEL_MASK) * weight
            }
            out[offset + xx] = pack(r, g, b)
        }
    }

    /** Vertical pass over a [width]-wide image, reading the rows each output row needs. */
    private fun vertical(source: RowSource, width: Int, height: Int, outHeight: Int): IntArray {
        val kernel = Kernel.of(height, outHeight)
        val out = IntArray(width * outHeight)
        val r = IntArray(width)
        val g = IntArray(width)
        val b = IntArray(width)
        val row = IntArray(width)
        for (yy in 0 until outHeight) {
            val min = kernel.bounds[yy * 2]
            val taps = kernel.bounds[yy * 2 + 1]
            val base = yy * kernel.size
            r.fill(HALF)
            g.fill(HALF)
            b.fill(HALF)
            for (y in 0 until taps) {
                source.read(min + y, row)
                val weight = kernel.weights[base + y]
                for (x in 0 until width) {
                    val pixel = row[x]
                    r[x] += ((pixel shr RED_SHIFT) and CHANNEL_MASK) * weight
                    g[x] += ((pixel shr GREEN_SHIFT) and CHANNEL_MASK) * weight
                    b[x] += (pixel and CHANNEL_MASK) * weight
                }
            }
            val offset = yy * width
            for (x in 0 until width) out[offset + x] = pack(r[x], g[x], b[x])
        }
        return out
    }

    private fun pack(r: Int, g: Int, b: Int): Int =
        OPAQUE or (clip8(r) shl RED_SHIFT) or (clip8(g) shl GREEN_SHIFT) or clip8(b)

    private fun clip8(sum: Int): Int = when {
        sum >= CLIP_MAX -> CHANNEL_MAX
        sum <= 0 -> 0
        else -> sum shr PRECISION_BITS
    }

    /** Resample.c `precompute_coeffs` + `normalize_coeffs_8bpc` for the bilinear filter. */
    private class Kernel(val outSize: Int, val size: Int, val bounds: IntArray, val weights: IntArray) {
        companion object {
            fun of(inSize: Int, outSize: Int): Kernel {
                val scale = inSize.toDouble() / outSize
                val filterScale = maxOf(scale, 1.0)
                // The bilinear filter's support is 1.0, widened when shrinking.
                val support = filterScale
                val size = ceil(support).toInt() * 2 + 1
                val bounds = IntArray(outSize * 2)
                val weights = IntArray(outSize * size)
                val k = DoubleArray(size)
                val ss = 1.0 / filterScale
                for (xx in 0 until outSize) {
                    val center = (xx + 0.5) * scale
                    // C casts truncate toward zero, as Kotlin's toInt() does.
                    val min = (center - support + 0.5).toInt().coerceAtLeast(0)
                    val taps = (center + support + 0.5).toInt().coerceAtMost(inSize) - min
                    var total = 0.0
                    for (x in 0 until taps) {
                        val t = abs((x + min - center + 0.5) * ss)
                        val w = if (t < 1.0) 1.0 - t else 0.0
                        k[x] = w
                        total += w
                    }
                    for (x in 0 until taps) {
                        val normalized = if (total != 0.0) k[x] / total else k[x]
                        // Bilinear weights are never negative: round half up.
                        weights[xx * size + x] = (0.5 + normalized * ONE).toInt()
                    }
                    bounds[xx * 2] = min
                    bounds[xx * 2 + 1] = taps
                }
                return Kernel(outSize, size, bounds, weights)
            }
        }
    }
}
