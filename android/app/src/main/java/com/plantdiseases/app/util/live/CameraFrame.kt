package com.plantdiseases.app.util.live

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import android.media.Image
import com.plantdiseases.app.util.PilResize
import java.nio.ByteBuffer

/** The upright picture of one update. Its boxes, votes and photos are all cut from this one object. */
internal interface LiveImage {
    val width: Int
    val height: Int

    /** Scales [area] with Pillow's bilinear filter to opaque RGB, row by row from the start of [into]. */
    fun scale(area: LeafTile, outWidth: Int, outHeight: Int, into: IntArray)
}

/** One plane of a camera image, on loan until the image is closed. */
internal class YuvPlane(val bytes: ByteBuffer, val rowStride: Int, val pixelStride: Int)

/** The three planes of a YUV_420_888 image. U and V may share memory, in either order. */
internal class YuvPlanes(val y: YuvPlane, val u: YuvPlane, val v: YuvPlane) {
    companion object {
        fun of(image: Image): YuvPlanes {
            val (y, u, v) = image.planes.map { YuvPlane(it.buffer, it.rowStride, it.pixelStride) }
            return YuvPlanes(y, u, v)
        }
    }
}

/**
 * A copy of the visible part of one camera image. The planes are copied as they are, in blocks, so
 * the camera thread is free again at once. The arrays are reused for every image.
 */
internal class CameraFrame : LiveImage {
    private val y = PlaneCopy()
    private val u = PlaneCopy()
    private val v = PlaneCopy()
    private val scaler = PlaneScaler()

    /** The size as the sensor sees it, before the turn. */
    var sensorWidth = 0
        private set
    var sensorHeight = 0
        private set

    /** The clockwise turn in degrees that makes the picture upright. */
    var rotation = 0
        private set
    var timestampMs = 0L
        private set
    var view: ArView? = null
        private set

    private val sideways get() = rotation == 90 || rotation == 270
    override val width get() = if (sideways) sensorHeight else sensorWidth
    override val height get() = if (sideways) sensorWidth else sensorHeight

    /** The copied luma plane, without any padding. */
    val luma get() = YuvPlane(ByteBuffer.wrap(y.bytes), y.stride, 1)

    fun copy(planes: YuvPlanes, crop: Rect, rotation: Int, timestampMs: Long, view: ArView? = null) {
        require(rotation in 0..270 && rotation % 90 == 0) { "Unexpected rotation $rotation" }
        // Whole chroma samples keep the colours aligned with the brightness.
        val left = crop.left and 1.inv()
        val top = crop.top and 1.inv()
        sensorWidth = (crop.right - left) and 1.inv()
        sensorHeight = (crop.bottom - top) and 1.inv()
        require(left >= 0 && top >= 0 && sensorWidth > 0 && sensorHeight > 0) { "Empty camera crop" }
        this.rotation = rotation
        this.timestampMs = timestampMs
        this.view = view
        y.copy(planes.y, left, top, sensorWidth, sensorHeight)
        u.copy(planes.u, left / 2, top / 2, sensorWidth / 2, sensorHeight / 2)
        v.copy(planes.v, left / 2, top / 2, sensorWidth / 2, sensorHeight / 2)
    }

    override fun scale(area: LeafTile, outWidth: Int, outHeight: Int, into: IntArray) {
        val turned = area.turned(rotation, sensorWidth, sensorHeight)
        val columns = if (sideways) outHeight else outWidth
        val rows = if (sideways) outWidth else outHeight
        scaler.fit(turned, columns, rows)
        for (row in 0 until rows) {
            val pixels = scaler.row(y, u, v, row)
            put(pixels, columns, row, rows, rotation, into)
        }
    }
}

/** The same area before the turn that makes the picture upright. */
internal fun LeafTile.turned(rotation: Int, sensorWidth: Int, sensorHeight: Int): LeafTile = when (rotation) {
    90 -> LeafTile(y, sensorHeight - x - width, height, width)
    180 -> LeafTile(sensorWidth - x - width, sensorHeight - y - height, width, height)
    270 -> LeafTile(sensorWidth - y - height, x, height, width)
    else -> this
}

/** Writes one row of the turned picture to its place in the upright one. */
private fun put(pixels: IntArray, columns: Int, row: Int, rows: Int, rotation: Int, into: IntArray) {
    if (rotation == 0) {
        System.arraycopy(pixels, 0, into, row * columns, columns)
        return
    }
    var to = when (rotation) {
        90 -> rows - 1 - row
        180 -> (rows - row) * columns - 1
        else -> (columns - 1) * rows + row
    }
    val step = when (rotation) {
        90 -> rows
        180 -> -1
        else -> -rows
    }
    for (column in 0 until columns) {
        into[to] = pixels[column]
        to += step
    }
}

/** The cropped rows of one plane. Interleaved chroma stays interleaved, so every row is one block copy. */
private class PlaneCopy {
    var bytes = ByteArray(0)
        private set
    var stride = 0
        private set
    var step = 1
        private set

    fun copy(plane: YuvPlane, left: Int, top: Int, columns: Int, rows: Int) {
        step = plane.pixelStride
        // The last row of a plane may end right after its last sample.
        stride = (columns - 1) * step + 1
        if (bytes.size < stride * rows) bytes = ByteArray(stride * rows)
        val source = plane.bytes
        val origin = source.position()
        try {
            for (row in 0 until rows) {
                source.position(origin + (top + row) * plane.rowStride + left * step)
                source.get(bytes, row * stride, stride)
            }
        } finally {
            source.position(origin)
        }
    }
}

/**
 * Cuts and scales one region straight from the planes. Brightness and colour are filtered in their
 * own resolution and only finished pixels become RGB, so a full-size RGB picture never exists.
 */
private class PlaneScaler {
    private val across = PilResize.Kernel()
    private val down = PilResize.Kernel()
    private val colourAcross = PilResize.Kernel()
    private val colourDown = PilResize.Kernel()
    private var left = 0
    private var right = 0
    private var sums = IntArray(0)
    private var luma = IntArray(0)
    private var blue = IntArray(0)
    private var red = IntArray(0)

    fun fit(area: LeafTile, columns: Int, rows: Int) {
        left = area.x
        right = area.x + area.width
        val top = area.y
        val bottom = area.y + area.height
        across.fit(left.toDouble(), right.toDouble(), left, right, columns)
        down.fit(top.toDouble(), bottom.toDouble(), top, bottom, rows)
        colourAcross.fit(left / 2.0, right / 2.0, left / 2, (right + 1) / 2, columns)
        colourDown.fit(top / 2.0, bottom / 2.0, top / 2, (bottom + 1) / 2, rows)
        if (sums.size < right) sums = IntArray(right)
        if (luma.size < columns) {
            luma = IntArray(columns)
            blue = IntArray(columns)
            red = IntArray(columns)
        }
    }

    /** One finished row as RGB pixels. Borrowed until the next call. */
    fun row(y: PlaneCopy, u: PlaneCopy, v: PlaneCopy, index: Int): IntArray {
        filter(y, down, across, index, left, right, luma)
        filter(u, colourDown, colourAcross, index, left / 2, (right + 1) / 2, blue)
        filter(v, colourDown, colourAcross, index, left / 2, (right + 1) / 2, red)
        for (x in 0 until across.outSize) luma[x] = Bt601.rgb(luma[x], blue[x], red[x])
        return luma
    }

    /** Down first, then across, with a rounded byte in between as Pillow has it. */
    private fun filter(
        plane: PlaneCopy,
        down: PilResize.Kernel,
        across: PilResize.Kernel,
        index: Int,
        from: Int,
        until: Int,
        out: IntArray,
    ) {
        val sums = sums
        sums.fill(PilResize.HALF, from, until)
        val first = down.bounds[index * 2]
        val taps = down.bounds[index * 2 + 1]
        val base = index * down.size
        var tap = 0
        while (tap < taps) {
            val weight = down.weights[base + tap]
            // Two source rows in one sweep save half of the loads and stores of the sums.
            val next = if (tap + 1 < taps) down.weights[base + tap + 1] else 0
            val start = (first + tap) * plane.stride + from * plane.step
            if (next != 0) {
                addPair(plane, start, weight, next, sums, from, until)
            } else if (weight != 0) {
                add(plane, start, weight, sums, from, until)
            }
            tap += 2
        }
        for (x in from until until) sums[x] = sums[x] shr PilResize.PRECISION_BITS
        val bounds = across.bounds
        val weights = across.weights
        val size = across.size
        for (x in 0 until across.outSize) {
            val start = bounds[x * 2]
            val count = bounds[x * 2 + 1]
            val offset = x * size
            var sum = PilResize.HALF
            for (i in 0 until count) sum += sums[start + i] * weights[offset + i]
            out[x] = sum shr PilResize.PRECISION_BITS
        }
    }

    private fun add(plane: PlaneCopy, start: Int, weight: Int, sums: IntArray, from: Int, until: Int) {
        val bytes = plane.bytes
        val step = plane.step
        var at = start
        for (x in from until until) {
            sums[x] += (bytes[at].toInt() and 255) * weight
            at += step
        }
    }

    private fun addPair(plane: PlaneCopy, start: Int, weight: Int, next: Int, sums: IntArray, from: Int, until: Int) {
        val bytes = plane.bytes
        val step = plane.step
        val stride = plane.stride
        var at = start
        for (x in from until until) {
            sums[x] += (bytes[at].toInt() and 255) * weight + (bytes[at + stride].toInt() and 255) * next
            at += step
        }
    }
}

/** Limited-range BT.601, the conversion every earlier build used, in 8-bit fixed point. */
internal object Bt601 {
    fun rgb(y: Int, u: Int, v: Int): Int {
        val c = 298 * (y - 16).coerceAtLeast(0) + 128
        val cb = u - 128
        val cr = v - 128
        val r = ((c + 409 * cr) shr 8).coerceIn(0, 255)
        val g = ((c - 100 * cb - 208 * cr) shr 8).coerceIn(0, 255)
        val b = ((c + 516 * cb) shr 8).coerceIn(0, 255)
        return (0xff shl 24) or (r shl 16) or (g shl 8) or b
    }
}

/**
 * The visible part of a full-resolution still, decoded once and still turned as the sensor saw it.
 * It is used on one thread at a time and must be closed, because it holds tens of megabytes.
 */
internal class StillImage(private val bitmap: Bitmap, private val rotation: Int) :
    LiveImage,
    AutoCloseable {
    private val sideways get() = rotation == 90 || rotation == 270
    override val width get() = if (sideways) bitmap.height else bitmap.width
    override val height get() = if (sideways) bitmap.width else bitmap.height

    override fun scale(area: LeafTile, outWidth: Int, outHeight: Int, into: IntArray) {
        val turned = area.turned(rotation, bitmap.width, bitmap.height)
        val columns = if (sideways) outHeight else outWidth
        val rows = if (sideways) outWidth else outHeight
        val scaled = PilResize.resize(turned.width, turned.height, columns, rows) { row, line ->
            bitmap.getPixels(line, 0, turned.width, turned.x, turned.y + row, turned.width, 1)
        }
        val line = IntArray(columns)
        for (row in 0 until rows) {
            System.arraycopy(scaled, row * columns, line, 0, columns)
            put(line, columns, row, rows, rotation, into)
        }
    }

    override fun close() = bitmap.recycle()

    companion object {
        // Forty megabytes. A phone held upright shows less than half of a 4:3 photo anyway.
        private const val MAX_PIXELS = 10_000_000L
        private const val MAX_SAMPLE = 4

        /** Decodes only [crop], coarser when it is too large for the memory. Null when it cannot be read. */
        fun decode(jpeg: ByteArray, crop: Rect, rotation: Int): StillImage? {
            val decoder = BitmapRegionDecoder.newInstance(jpeg, 0, jpeg.size)
            try {
                val area = Rect(0, 0, decoder.width, decoder.height)
                if (!area.intersect(crop)) return null
                val options = BitmapFactory.Options().apply { inSampleSize = 1 }
                val pixels = area.width().toLong() * area.height()
                while (pixels / (options.inSampleSize * options.inSampleSize) > MAX_PIXELS) options.inSampleSize *= 2
                while (options.inSampleSize <= MAX_SAMPLE) {
                    try {
                        return decoder.decodeRegion(area, options)?.let { StillImage(it, rotation) }
                    } catch (_: OutOfMemoryError) {
                        options.inSampleSize *= 2
                    }
                }
                return null
            } finally {
                decoder.recycle()
            }
        }
    }
}
