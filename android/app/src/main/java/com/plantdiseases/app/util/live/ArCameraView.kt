package com.plantdiseases.app.util.live

import java.util.concurrent.atomic.AtomicReferenceArray
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt

/** A world-space point from ARCore, expressed in metres. */
data class ArWorldPoint(val x: Float, val y: Float, val z: Float) {
    val finite: Boolean
        get() = x.isFinite() && y.isFinite() && z.isFinite()

    internal fun shifted(dx: Float, dy: Float, dz: Float) = ArWorldPoint(x + dx, y + dy, z + dz)

    internal fun distanceTo(other: ArWorldPoint): Float {
        val dx = x - other.x
        val dy = y - other.y
        val dz = z - other.z
        return sqrt(dx * dx + dy * dy + dz * dz)
    }
}

/**
 * The camera at one frame: where it was and how its lens maps metres to the view. View positions run
 * from 0 to 1, right and down, over exactly the part of the camera picture that is on screen.
 * Immutable, so the render thread can hand it to any other thread.
 *
 * [pose] is the display-oriented camera-to-world matrix, column major: +X right, +Y up, -Z ahead.
 */
internal class ArCameraView(
    val timestampMs: Long,
    private val pose: FloatArray,
    private val focalX: Float,
    private val focalY: Float,
    private val centreX: Float,
    private val centreY: Float,
) {
    val position = ArWorldPoint(pose[12], pose[13], pose[14])

    /** Metres along the optical axis. Negative behind the camera. */
    fun depth(point: ArWorldPoint): Float = -along(8, point)

    /** The point's horizontal place in the view, for its own [depth]. */
    fun across(point: ArWorldPoint, depth: Float): Float = centreX + focalX * along(0, point) / depth

    /** The point's vertical place in the view, for its own [depth]. */
    fun down(point: ArWorldPoint, depth: Float): Float = centreY - focalY * along(4, point) / depth

    /** The world point seen at a place in the view, [depth] metres along the optical axis. */
    fun point(u: Float, v: Float, depth: Float): ArWorldPoint {
        val x = (u - centreX) * depth / focalX
        val y = (centreY - v) * depth / focalY

        fun axis(i: Int) = pose[i] * x + pose[i + 4] * y - pose[i + 8] * depth + pose[i + 12]

        return ArWorldPoint(axis(0), axis(1), axis(2))
    }

    /** How far away something [meters] long is when it fills [box]. */
    fun distanceFor(box: Box, meters: Float): Float = meters / max(box.width / focalX, box.height / focalY)

    /**
     * Moves a box found in the [earlier] view to this one. [place] is about where the leaf is in
     * space. Null when the leaf is now behind the camera or outside the view.
     */
    fun follow(box: Box, earlier: ArCameraView, place: ArWorldPoint): Box? {
        val before = earlier.depth(place)
        val now = depth(place)
        // Written so that a NaN ends here too.
        if (!(before > NEAREST_METERS && now > NEAREST_METERS)) return null
        val scale = (before / now).coerceIn(1f / MAX_SCALE, MAX_SCALE)
        val x = box.centerX + across(place, now) - earlier.across(place, before)
        val y = box.centerY + down(place, now) - earlier.down(place, before)
        val halfWidth = box.width * scale / 2f
        val halfHeight = box.height * scale / 2f
        val moved = Box(x - halfWidth, y - halfHeight, x + halfWidth, y + halfHeight)
        val onScreen = moved.right > 0f &&
            moved.left < 1f &&
            moved.bottom > 0f &&
            moved.top < 1f
        return moved.takeIf { onScreen }
    }

    private fun along(column: Int, point: ArWorldPoint): Float =
        pose[column] * (point.x - pose[12]) +
            pose[column + 1] * (point.y - pose[13]) +
            pose[column + 2] * (point.z - pose[14])

    companion object {
        private const val NEAREST_METERS = 0.05f
        private const val MAX_SCALE = 4f

        /**
         * [projection] is ARCore's matrix for drawing on top of the camera picture. It already
         * contains the display rotation and the crop to the view, so no other rotation is needed.
         */
        fun of(timestampMs: Long, pose: FloatArray, projection: FloatArray): ArCameraView? {
            val focalX = projection[0] / 2f
            val focalY = projection[5] / 2f
            val centreX = (1f - projection[8]) / 2f
            val centreY = (1f + projection[9]) / 2f
            val usable = focalX > 0f &&
                focalY > 0f &&
                (focalX + focalY + centreX + centreY).isFinite() &&
                pose.all { it.isFinite() }
            return if (usable) ArCameraView(timestampMs, pose, focalX, focalY, centreX, centreY) else null
        }
    }
}

/**
 * The camera views of the last seconds. Only the render thread writes, one per camera frame. Any
 * thread reads without waiting.
 */
internal class ArViewHistory {
    private val views = AtomicReferenceArray<ArCameraView?>(SIZE)
    private var next = 0

    /** The newest view. Null while ARCore does not know where the camera is. */
    @Volatile
    var latest: ArCameraView? = null
        private set

    fun add(view: ArCameraView) {
        views.set(next, view)
        next = (next + 1) % SIZE
        latest = view
    }

    fun lost() {
        latest = null
    }

    /** The view a detector image was taken with. */
    fun at(timestampMs: Long): ArCameraView? {
        var best: ArCameraView? = null
        var bestGap = MAX_GAP_MS + 1
        for (i in 0 until SIZE) {
            val view = views.get(i) ?: continue
            val gap = abs(view.timestampMs - timestampMs)
            if (gap < bestGap) {
                best = view
                bestGap = gap
            }
        }
        return best
    }

    private companion object {
        // Three seconds at 30 frames per second. A leaf is kept 600 ms after its last detection.
        const val SIZE = 90
        const val MAX_GAP_MS = 40L
    }
}
