package com.plantdiseases.app.util.live

import java.nio.ByteBuffer

internal data class ArStreamSize(val width: Int, val height: Int, val texturePixels: Long) {
    private val pixels = width.toLong() * height

    companion object {
        /** Input is already filtered to rear 30 fps. Retain the session default if none fit. */
        fun best(sizes: List<ArStreamSize>): Int? = sizes.indices
            .filter { sizes[it].pixels in 1L..1920L * 1080 }
            .maxWithOrNull(compareBy({ sizes[it].pixels }, { sizes[it].texturePixels }))
    }
}

/** Main-thread hysteresis. Give a tap priority and let auto-cancel resume continuous AF. */
internal class LeafMetering {
    private var next = 0L
    private var previous: VisibleLeaf? = null

    fun tapped(now: Long) {
        next = now + 5_000
        previous = null
    }

    fun target(leaves: List<VisibleLeaf>, now: Long): Box? {
        if (now < next) return null
        val main = leaves.firstOrNull { it.locked } ?: leaves.maxByOrNull { it.box.width * it.box.height } ?: return null
        val last = previous
        if (last != null && main.id == last.id && main.box.iou(last.box) >= 0.6f && now < next + 4_000) {
            return null
        }
        next = now + 4_000
        previous = main
        return main.box
    }
}

/** Cached row storage for both planar and interleaved YUV_420_888, including padded final rows. */
internal class YuvRows {
    private var bytes = ByteArray(0)
    private var stride = 0
    private var step = 0
    private var offset = 0
    private var length = 0
    private var buffer: ByteBuffer? = null

    fun bind(source: ByteBuffer, rowStride: Int, pixelStride: Int, columns: Int) {
        buffer = source
        offset = source.position()
        stride = rowStride
        step = pixelStride
        length = (columns - 1) * step + 1
        if (bytes.size < length) bytes = ByteArray(length)
    }

    fun read(row: Int) {
        val source = checkNotNull(buffer)
        source.position(offset + row * stride)
        source.get(bytes, 0, length)
    }

    fun release() {
        buffer = null
    }

    operator fun get(column: Int) = bytes[column * step].toInt() and 255
}

/** Borrow pixels only until the worker releases its busy flag. The overlay gets its own bitmap. */
internal class UprightYuv {
    val y = YuvRows()
    val u = YuvRows()
    val v = YuvRows()
    private var pixels = IntArray(0)

    fun convert(width: Int, height: Int, degrees: Int): IntArray {
        if (pixels.size != width * height) pixels = IntArray(width * height)
        val dx = when (degrees) {
            90 -> height
            180 -> -1
            270 -> -height
            else -> 1
        }
        for (row in 0 until height) {
            y.read(row)
            if (row % 2 == 0) {
                u.read(row / 2)
                v.read(row / 2)
            }
            var dst = when (degrees) {
                90 -> height - 1 - row
                180 -> pixels.lastIndex - row * width
                270 -> (width - 1) * height + row
                else -> row * width
            }
            for (column in 0 until width step 2) {
                val cb = u[column / 2] - 128
                val cr = v[column / 2] - 128
                val red = 409 * cr
                val green = -100 * cb - 208 * cr
                val blue = 516 * cb
                pixels[dst] = pack(y[column], red, green, blue)
                dst += dx
                if (column + 1 < width) {
                    pixels[dst] = pack(y[column + 1], red, green, blue)
                    dst += dx
                }
            }
        }
        return pixels
    }

    private fun pack(value: Int, red: Int, green: Int, blue: Int): Int {
        val c = 298 * (value - 16).coerceAtLeast(0) + 128
        val r = ((c + red) shr 8).coerceIn(0, 255)
        val g = ((c + green) shr 8).coerceIn(0, 255)
        val b = ((c + blue) shr 8).coerceIn(0, 255)
        return (0xff shl 24) or (r shl 16) or (g shl 8) or b
    }
}

/** CameraX RGBA bytes, cropped before rotation. Keep the same pixels for detection and judging. */
internal class UprightRgba {
    private var row = ByteArray(0)
    private var pixels = IntArray(0)

    fun convert(
        buffer: ByteBuffer,
        stride: Int,
        left: Int,
        top: Int,
        width: Int,
        height: Int,
        rotation: Int,
    ): IntArray {
        if (row.size < width * 4) row = ByteArray(width * 4)
        if (pixels.size != width * height) pixels = IntArray(width * height)
        val step = when (rotation) {
            90 -> height
            180 -> -1
            270 -> -height
            else -> 1
        }
        val origin = buffer.position()
        try {
            for (y in 0 until height) {
                buffer.position(origin + (y + top) * stride + left * 4)
                buffer.get(row, 0, width * 4)
                var dst = when (rotation) {
                    90 -> height - 1 - y
                    180 -> pixels.lastIndex - y * width
                    270 -> (width - 1) * height + y
                    else -> y * width
                }
                for (offset in 0 until width * 4 step 4) {
                    pixels[dst] = (0xff shl 24) or ((row[offset].toInt() and 255) shl 16) or
                        ((row[offset + 1].toInt() and 255) shl 8) or (row[offset + 2].toInt() and 255)
                    dst += step
                }
            }
        } finally {
            buffer.position(origin)
        }
        return pixels
    }
}
