package com.plantdiseases.app.util.live

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** The same move backwards. */
internal fun FrameShift.inverse(): FrameShift = FrameShift(-dx / scale, -dy / scale, 1f / scale)

/** A move measured in the sensor's picture, as it looks after the turn by [rotation] degrees. */
internal fun FrameShift.turned(rotation: Int): FrameShift = when (rotation) {
    90 -> FrameShift(-dy, dx, scale)
    180 -> FrameShift(-dx, -dy, scale)
    270 -> FrameShift(dy, -dx, scale)
    else -> this
}

/**
 * How the camera moves from image to image, so that boxes stay on their leaves between two detector
 * updates. One thread measures, any thread asks. Unknown is an answer: a plain wall or a blurred
 * swing gives no move instead of a wrong one.
 */
internal class CameraMotion : BoxMotion {
    private val grid = LumaGrid()
    private val estimator = MotionEstimator()
    private val history = MotionHistory()

    @Volatile
    private var latest: Latest? = null

    /** Mean brightness of the newest image, 0 to 1. Available before any leaf is found. */
    @Volatile
    var brightness: Float? = null
        private set

    /** All boxes of one update ask for the same move, so it is worked out once per camera image. */
    private class Latest(val version: Int, val fromMs: Long, val shift: FrameShift?)

    /** Measures one more camera image. [left] to [height] are the visible part in sensor pixels. */
    fun track(plane: YuvPlane, left: Int, top: Int, width: Int, height: Int, rotation: Int, timestampMs: Long) {
        val columns = if (width >= height) LONG_SIDE else shortSide(width, height)
        val rows = if (width >= height) shortSide(height, width) else LONG_SIDE
        val picture = estimator.next(columns, rows)
        grid.read(plane, left, top, width, height, columns, rows, picture)
        val place = estimator.track()
        brightness = (estimator.mean - BLACK) / WHITE_RANGE
        if (place != null) history.add(timestampMs, estimator.scene, place.turned(rotation))
    }

    /** The move between two images. Null when the camera lost its bearings in between. */
    fun between(fromMs: Long, toMs: Long): FrameShift? = history.between(fromMs, toMs)

    /** Whether the phone has been held still for a moment, sharp enough for a photo. */
    fun steady(nowMs: Long): Boolean = history.steady(nowMs)

    override fun project(leaf: VisibleLeaf): Box? {
        val version = history.version
        val known = latest?.takeIf { it.version == version && it.fromMs == leaf.seenMs }
            ?: Latest(version, leaf.seenMs, history.since(leaf.seenMs)).also { latest = it }
        // Without a known move the last place is the best guess, and it only lasts one update.
        val box = known.shift?.apply(leaf.box) ?: leaf.box
        val onScreen = box.right > 0f &&
            box.left < 1f &&
            box.bottom > 0f &&
            box.top < 1f
        return box.takeIf { onScreen }
    }

    private companion object {
        const val LONG_SIDE = 96

        /** Camera luma runs from 16 for black to 235 for white. */
        const val BLACK = 16f
        const val WHITE_RANGE = 219f

        /** A multiple of four, so that the picture can be halved twice. */
        fun shortSide(short: Int, long: Int) = max(16, (LONG_SIDE * short / (4f * long)).roundToInt() * 4)
    }
}

/** Averages the visible luma into a small grid. It reads four source rows per cell, every other pixel. */
private class LumaGrid {
    private var line = ByteArray(0)
    private var sums = IntArray(0)

    fun read(plane: YuvPlane, left: Int, top: Int, width: Int, height: Int, columns: Int, rows: Int, into: FloatArray) {
        if (line.size < width) line = ByteArray(width)
        if (sums.size < columns) sums = IntArray(columns)
        val source = plane.bytes
        val origin = source.position()
        try {
            for (row in 0 until rows) {
                val from = row * height / rows
                val span = (row + 1) * height / rows - from
                sums.fill(0)
                for (sample in 0 until ROWS_PER_CELL) {
                    val y = top + from + (2 * sample + 1) * span / (2 * ROWS_PER_CELL)
                    source.position(origin + y * plane.rowStride + left)
                    source.get(line, 0, width)
                    add(width, columns)
                }
                for (column in 0 until columns) {
                    val start = column * width / columns
                    val end = (column + 1) * width / columns
                    into[row * columns + column] = sums[column].toFloat() / (ROWS_PER_CELL * ((end - start + 1) / 2))
                }
            }
        } finally {
            source.position(origin)
        }
    }

    private fun add(width: Int, columns: Int) {
        val line = line
        var end = 0
        for (column in 0 until columns) {
            var x = end
            end = (column + 1) * width / columns
            var sum = 0
            while (x < end) {
                sum += line[x].toInt() and 255
                x += 2
            }
            sums[column] += sum
        }
    }

    private companion object {
        const val ROWS_PER_CELL = 4
    }
}

/** A small grey picture with its two halvings, brightness and contrast taken out. */
private class LumaPyramid(val columns: Int, val rows: Int) {
    val levels = Array(LEVELS) { FloatArray((columns shr it) * (rows shr it)) }
    var mean = 0f
        private set
    var contrast = 0f
        private set

    fun build() {
        val base = levels[0]
        var sum = 0f
        for (value in base) sum += value
        mean = sum / base.size
        var squares = 0f
        for (value in base) squares += (value - mean) * (value - mean)
        contrast = sqrt(squares / base.size)
        val gain = 1f / max(contrast, 0.001f)
        for (i in base.indices) base[i] = (base[i] - mean) * gain
        for (level in 1 until LEVELS) halve(levels[level - 1], levels[level], columns shr level, rows shr level)
    }

    private fun halve(source: FloatArray, into: FloatArray, columns: Int, rows: Int) {
        val stride = columns * 2
        for (y in 0 until rows) {
            for (x in 0 until columns) {
                val at = 2 * y * stride + 2 * x
                into[y * columns + x] = 0.25f * (source[at] + source[at + 1] + source[at + stride] + source[at + stride + 1])
            }
        }
    }

    companion object {
        const val LEVELS = 3
    }
}

/**
 * Aligns each picture with a key picture (Lucas and Kanade, inverse compositional): scale, shift and
 * a brightness offset, coarse to fine, after a small search for fast moves. Measuring against a key
 * and not against the previous picture keeps a phone that is held still from drifting.
 *
 * One thread only. Units are cells of the grid until [track] turns them into parts of the view.
 */
internal class MotionEstimator {
    private var key = LumaPyramid(4, 4)
    private var current = key
    private var hasKey = false
    private var keyTexture = 0f

    /** Where the key picture is in the current scene. */
    private var keyPlace = FrameShift()
    private var misses = 0

    // The newest estimate against the key: scale, shift in cells and brightness.
    private var scale = 1f
    private var x = 0f
    private var y = 0f
    private var light = 0f
    private var match = 0f
    private var overlap = 0f
    private val normal = DoubleArray(20)
    private var window = FloatArray(0)

    /** Changes when the camera lost its bearings. Places of two scenes cannot be compared. */
    var scene = 0
        private set

    /** Mean luma of the newest picture. */
    var mean = 0f
        private set

    /** The buffer for the next picture. Fill it, then call [track]. */
    fun next(columns: Int, rows: Int): FloatArray {
        if (key.columns != columns || key.rows != rows) {
            key = LumaPyramid(columns, rows)
            current = LumaPyramid(columns, rows)
            hasKey = false
        }
        return current.levels[0]
    }

    /** The place of the new picture since the scene began, or null when it cannot be told. */
    fun track(): FrameShift? {
        current.build()
        mean = current.mean
        if (!hasKey) return restart()
        val before = floatArrayOf(scale, x, y, light)
        if (!align()) {
            scale = before[0]
            x = before[1]
            y = before[2]
            light = before[3]
            // One blurred picture is common. The next ones can still match the same key.
            return if (++misses >= MAX_MISSES) restart() else null
        }
        misses = 0
        val place = keyPlace.then(FrameShift(x / current.columns, y / current.rows, scale))
        val far = abs(x) > current.columns * FAR ||
            abs(y) > current.rows * FAR ||
            abs(scale - 1f) > FAR_SCALE ||
            match < WEAK_MATCH
        if (far) useAsKey(place)
        return place
    }

    private fun restart(): FrameShift? {
        scene++
        misses = 0
        useAsKey(FrameShift())
        val usable = key.contrast >= MIN_CONTRAST && keyTexture >= MIN_TEXTURE
        hasKey = usable
        return if (usable) keyPlace else null
    }

    private fun useAsKey(place: FrameShift) {
        val old = key
        key = current
        current = old
        hasKey = true
        keyPlace = place
        keyTexture = texture(key)
        scale = 1f
        x = 0f
        y = 0f
        light = 0f
    }

    private fun align(): Boolean {
        if (current.contrast < MIN_CONTRAST || keyTexture < MIN_TEXTURE) return false
        search()
        for (level in LumaPyramid.LEVELS - 1 downTo 0) refine(level)
        return match > MIN_MATCH && overlap > MIN_OVERLAP && scale in 0.5f..2f
    }

    /**
     * How well a shift can be seen in the weaker direction: the smaller eigenvalue of the gradients.
     * It is near zero for stripes, where a move along them cannot be measured.
     */
    private fun texture(picture: LumaPyramid): Float {
        val columns = picture.columns shr 1
        val rows = picture.rows shr 1
        val values = picture.levels[1]
        var xx = 0f
        var xy = 0f
        var yy = 0f
        for (row in 1 until rows - 1) {
            for (column in 1 until columns - 1) {
                val at = row * columns + column
                val dx = (values[at + 1] - values[at - 1]) * 0.5f
                val dy = (values[at + columns] - values[at - columns]) * 0.5f
                xx += dx * dx
                xy += dx * dy
                yy += dy * dy
            }
        }
        val count = (columns - 2) * (rows - 2)
        return ((xx + yy) / 2f - hypot((xx - yy) / 2f, xy)) / count
    }

    /** Tries whole steps of the coarsest picture around the last estimate. */
    private fun search() {
        val level = LumaPyramid.LEVELS - 1
        val columns = current.columns shr level
        val rows = current.rows shr level
        val stride = columns + 2 * REACH
        warp(current.levels[level], columns, rows, stride)
        val keys = key.levels[level]
        var best = Float.MAX_VALUE
        var middle = Float.MAX_VALUE
        var bestX = 0
        var bestY = 0
        for (dy in -REACH..REACH) {
            for (dx in -REACH..REACH) {
                val cost = cost(keys, columns, rows, (REACH + dy) * stride + REACH + dx, stride)
                if (dx == 0 && dy == 0) middle = cost
                val total = cost + 0.01f * (abs(dx) + abs(dy))
                if (total < best) {
                    best = total
                    bestX = dx
                    bestY = dy
                }
            }
        }
        // Only a clearly better place is worth leaving the last estimate for.
        if (best < middle * 0.85f) {
            x += scale * bestX * (1 shl level)
            y += scale * bestY * (1 shl level)
        }
    }

    /** The current picture as the last estimate sees it, with a margin for the search. */
    private fun warp(picture: FloatArray, columns: Int, rows: Int, stride: Int) {
        val height = rows + 2 * REACH
        if (window.size < stride * height) window = FloatArray(stride * height)
        val part = columns.toFloat() / current.columns
        val centreX = (columns - 1) / 2f
        val centreY = (rows - 1) / 2f
        for (row in 0 until height) {
            val fromY = centreY + scale * (row - REACH - centreY) + y * part
            for (column in 0 until stride) {
                val fromX = centreX + scale * (column - REACH - centreX) + x * part
                val inside = fromX >= 0f &&
                    fromY >= 0f &&
                    fromX < columns - 1 &&
                    fromY < rows - 1
                window[row * stride + column] = if (inside) sample(picture, columns, fromX, fromY) else OUTSIDE
            }
        }
    }

    private fun cost(keys: FloatArray, columns: Int, rows: Int, start: Int, stride: Int): Float {
        val window = window
        var sum = 0f
        var count = 0
        for (row in 0 until rows) {
            for (column in 0 until columns) {
                val value = window[start + row * stride + column]
                if (value == OUTSIDE) continue
                sum += abs(value - keys[row * columns + column]).coerceAtMost(1.5f)
                count++
            }
        }
        return if (count * 2 < columns * rows) Float.MAX_VALUE else sum / count
    }

    private fun sample(picture: FloatArray, columns: Int, atX: Float, atY: Float): Float {
        val left = atX.toInt()
        val top = atY.toInt()
        val partX = atX - left
        val partY = atY - top
        val at = top * columns + left
        val above = picture[at] + (picture[at + 1] - picture[at]) * partX
        val below = picture[at + columns] + (picture[at + columns + 1] - picture[at + columns]) * partX
        return above + (below - above) * partY
    }

    private fun refine(level: Int) {
        val columns = current.columns shr level
        val rows = current.rows shr level
        val part = 1f / (1 shl level)
        x *= part
        y *= part
        for (step in 0 until STEPS) {
            if (!improve(level, columns, rows)) break
        }
        if (level == 0) compare(columns, rows)
        x /= part
        y /= part
    }

    /** One Gauss-Newton step. False when it changed next to nothing or cannot be solved. */
    private fun improve(level: Int, columns: Int, rows: Int): Boolean {
        accumulate(key.levels[level], current.levels[level], columns, rows)
        // Damping keeps a direction without texture at its last value instead of letting it run.
        val area = (columns * rows).toDouble()
        val damping = 0.003 * area
        normal[0] += damping * (columns * columns + rows * rows) / 12.0
        normal[6] += damping
        normal[12] += damping
        normal[18] += 0.001 * area
        if (!solve(normal)) return false
        val zoom = normal[4].toFloat().coerceIn(-0.2f, 0.2f)
        val moveX = normal[9].toFloat()
        val moveY = normal[14].toFloat()
        scale /= 1f + zoom
        x -= scale * moveX
        y -= scale * moveY
        light += normal[19].toFloat()
        return abs(moveX) + abs(moveY) + abs(zoom) * columns >= 0.01f
    }

    /** The normal equations for zoom, shift and light, four rows of five. Strong misfits count less. */
    private fun accumulate(keys: FloatArray, picture: FloatArray, columns: Int, rows: Int) {
        val scale = scale
        val shiftX = x
        val shiftY = y
        val light = light
        val centreX = (columns - 1) / 2f
        val centreY = (rows - 1) / 2f
        var zz = 0f
        var zx = 0f
        var zy = 0f
        var zl = 0f
        var xx = 0f
        var xy = 0f
        var xl = 0f
        var yy = 0f
        var yl = 0f
        var ll = 0f
        var rz = 0f
        var rx = 0f
        var ry = 0f
        var rl = 0f
        for (row in 1 until rows - 1) {
            val v = row - centreY
            val atY = centreY + scale * v + shiftY
            if (atY < 0f || atY >= rows - 1) continue
            for (column in 1 until columns - 1) {
                val u = column - centreX
                val atX = centreX + scale * u + shiftX
                if (atX < 0f || atX >= columns - 1) continue
                val at = row * columns + column
                val misfit = sample(picture, columns, atX, atY) - light - keys[at]
                val dx = (keys[at + 1] - keys[at - 1]) * 0.5f
                val dy = (keys[at + columns] - keys[at - columns]) * 0.5f
                val dz = dx * u + dy * v
                val weight = SPREAD / (SPREAD + misfit * misfit)
                val wz = weight * dz
                val wx = weight * dx
                val wy = weight * dy
                zz += wz * dz
                zx += wz * dx
                zy += wz * dy
                zl += wz
                xx += wx * dx
                xy += wx * dy
                xl += wx
                yy += wy * dy
                yl += wy
                ll += weight
                rz += wz * misfit
                rx += wx * misfit
                ry += wy * misfit
                rl += weight * misfit
            }
        }
        row(0, zz, zx, zy, zl, rz)
        row(1, zx, xx, xy, xl, rx)
        row(2, zy, xy, yy, yl, ry)
        row(3, zl, xl, yl, ll, rl)
    }

    private fun row(index: Int, a: Float, b: Float, c: Float, d: Float, result: Float) {
        val at = index * 5
        normal[at] = a.toDouble()
        normal[at + 1] = b.toDouble()
        normal[at + 2] = c.toDouble()
        normal[at + 3] = d.toDouble()
        normal[at + 4] = result.toDouble()
    }

    /** Correlation of the aligned pictures, and how much of the key is still in view. */
    private fun compare(columns: Int, rows: Int) {
        val keys = key.levels[0]
        val picture = current.levels[0]
        val centreX = (columns - 1) / 2f
        val centreY = (rows - 1) / 2f
        var count = 0
        var sumKey = 0f
        var sum = 0f
        var squaresKey = 0f
        var squares = 0f
        var products = 0f
        for (row in 1 until rows - 1) {
            val atY = centreY + scale * (row - centreY) + y
            if (atY < 0f || atY >= rows - 1) continue
            for (column in 1 until columns - 1) {
                val atX = centreX + scale * (column - centreX) + x
                if (atX < 0f || atX >= columns - 1) continue
                val value = sample(picture, columns, atX, atY)
                val expected = keys[row * columns + column]
                count++
                sum += value
                sumKey += expected
                squares += value * value
                squaresKey += expected * expected
                products += value * expected
            }
        }
        overlap = count.toFloat() / ((columns - 2) * (rows - 2))
        match = 0f
        if (count == 0) return
        val shared = products / count - sum / count * (sumKey / count)
        val spread = squares / count - sum / count * (sum / count)
        val spreadKey = squaresKey / count - sumKey / count * (sumKey / count)
        match = shared / sqrt(max(spread, 1e-6f) * max(spreadKey, 1e-6f))
    }

    private companion object {
        /** Steps of the coarsest picture searched each way, together a sixth of the long side. */
        const val REACH = 4
        const val OUTSIDE = Float.MAX_VALUE
        const val STEPS = 3
        const val SPREAD = 0.16f

        /** Grey levels. Less is a plain surface, where noise would decide. */
        const val MIN_CONTRAST = 4f
        const val MIN_TEXTURE = 0.006f
        const val MIN_MATCH = 0.6f
        const val MIN_OVERLAP = 0.35f
        const val WEAK_MATCH = 0.8f
        const val FAR = 0.2f
        const val FAR_SCALE = 0.12f
        const val MAX_MISSES = 4

        /** Solves four equations in place. The results end up in the fifth column. */
        fun solve(m: DoubleArray): Boolean {
            for (i in 0 until 4) {
                val pivot = m[i * 5 + i]
                if (!(pivot > 1e-9)) return false
                for (j in i + 1 until 4) {
                    val factor = m[j * 5 + i] / pivot
                    for (k in i until 5) m[j * 5 + k] -= factor * m[i * 5 + k]
                }
            }
            for (i in 3 downTo 0) {
                var value = m[i * 5 + 4]
                for (k in i + 1 until 4) value -= m[i * 5 + k] * m[k * 5 + 4]
                m[i * 5 + 4] = value / m[i * 5 + i]
            }
            return true
        }
    }
}

/** Where the camera was over the last seconds, in parts of the upright view. Any thread. */
internal class MotionHistory {
    private val times = LongArray(SIZE)
    private val scenes = IntArray(SIZE)
    private val places = Array(SIZE) { FrameShift() }
    private var count = 0

    /** Changes with every camera image. */
    @Volatile
    var version = 0
        private set

    @Synchronized
    fun add(timestampMs: Long, scene: Int, place: FrameShift) {
        if (count > 0 && timestampMs <= times[(count - 1) % SIZE]) return
        val at = count % SIZE
        times[at] = timestampMs
        scenes[at] = scene
        places[at] = place
        count++
        version++
    }

    /** The move since [fromMs], up to the newest image. */
    @Synchronized
    fun since(fromMs: Long): FrameShift? {
        if (count == 0) return null
        val newest = times[(count - 1) % SIZE]
        return if (fromMs >= newest) FrameShift() else between(fromMs, newest)
    }

    @Synchronized
    fun between(fromMs: Long, toMs: Long): FrameShift? {
        val from = find(fromMs)
        val to = find(toMs)
        if (from < 0 || to < 0) return null
        val scene = scenes[from % SIZE]
        if (scene != scenes[to % SIZE]) return null
        val start = at(from, fromMs) ?: return null
        val end = at(to, toMs) ?: return null
        return start.inverse().then(end)
    }

    @Synchronized
    fun steady(nowMs: Long): Boolean {
        val last = count - 1
        if (last < 0 || nowMs - times[last % SIZE] > MAX_GAP_MS) return false
        var first = last
        while (first > 0 && last - first < SIZE - 1 && times[last % SIZE] - times[first % SIZE] < STEADY_MS) first--
        if (times[last % SIZE] - times[first % SIZE] < STEADY_MS || last - first < 3) return false
        for (index in first until last) {
            if (scenes[index % SIZE] != scenes[last % SIZE]) return false
            val move = places[index % SIZE].inverse().then(places[last % SIZE])
            if (hypot(move.dx, move.dy) > STEADY_SHIFT || abs(move.scale - 1f) > STEADY_SHIFT) return false
        }
        return true
    }

    /** The newest entry that is not later than [timeMs], or -1 when it is too long ago. */
    private fun find(timeMs: Long): Int {
        for (index in count - 1 downTo max(0, count - SIZE)) {
            if (times[index % SIZE] <= timeMs) return index
        }
        return -1
    }

    /** The place at [timeMs], between two images when a photo was taken in between. */
    private fun at(index: Int, timeMs: Long): FrameShift? {
        val before = times[index % SIZE]
        val place = places[index % SIZE]
        if (before == timeMs) return place
        if (index == count - 1) return place.takeIf { timeMs - before <= MAX_GAP_MS }
        val next = (index + 1) % SIZE
        val gap = times[next] - before
        if (gap > MAX_BRIDGE_MS || scenes[next] != scenes[index % SIZE]) return null
        val part = (timeMs - before).toFloat() / gap
        val after = places[next]
        return FrameShift(
            place.dx + (after.dx - place.dx) * part,
            place.dy + (after.dy - place.dy) * part,
            place.scale + (after.scale - place.scale) * part,
        )
    }

    private companion object {
        /** Four seconds of camera images. A still is asked for, taken and searched well within that. */
        const val SIZE = 128
        const val MAX_GAP_MS = 120L
        const val MAX_BRIDGE_MS = 400L
        const val STEADY_MS = 250L
        const val STEADY_SHIFT = 0.012f
    }
}
