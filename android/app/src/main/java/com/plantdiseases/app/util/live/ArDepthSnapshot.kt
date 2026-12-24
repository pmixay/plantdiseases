package com.plantdiseases.app.util.live

import com.google.ar.core.Frame
import kotlin.math.abs

/**
 * What ARCore knows about distances in one camera image: the feature points it follows anyway, and
 * the camera view they were seen with. There is no depth map, because computing one for every frame
 * is the most expensive thing ARCore can be asked for. Leaves without enough feature points simply
 * have no position and are tracked by their boxes.
 *
 * [cloud] holds x, y, z and a confidence for every point. The copy is made on the render thread, and
 * all the work happens on the detector's thread. Nothing here leaves the memory of the phone.
 */
class ArDepthSnapshot internal constructor(
    private val view: ArCameraView,
    private val cloud: FloatArray,
) {
    /** Horizontal place, vertical place and distance of each point in this view. */
    private val seen by lazy(LazyThreadSafetyMode.NONE) { project() }

    /** The centre of [box] in space, or null unless the points on the leaf agree on its distance. */
    internal fun position(box: Box): ArWorldPoint? {
        if (!box.valid) return null
        val reachX = box.width * CORE
        val reachY = box.height * CORE
        val distances = FloatArray(MAX_POINTS)
        var count = 0
        for (i in seen.indices step 3) {
            if (abs(seen[i] - box.centerX) > reachX || abs(seen[i + 1] - box.centerY) > reachY) continue
            distances[count++] = seen[i + 2]
            if (count == MAX_POINTS) break
        }
        if (count < MIN_POINTS) return null
        distances.sort(0, count)
        // The largest group of points at about the same distance is the leaf. The rest is what
        // shows beside it. When there is no clear majority it could be either.
        var start = 0
        var size = 0
        var first = 0
        for (last in 0 until count) {
            while (distances[last] - distances[first] > SPREAD_METERS) first++
            if (last - first + 1 > size) {
                size = last - first + 1
                start = first
            }
        }
        if (size < MIN_POINTS || size * 10 < count * 6) return null
        return view.point(box.centerX, box.centerY, distances[start + size / 2]).takeIf { it.finite }
    }

    /** Whether a place found earlier is now in the middle half of [detection]. */
    internal fun reprojectsInside(point: ArWorldPoint, detection: Box): Boolean {
        val depth = view.depth(point)
        if (!point.finite || depth <= 0f) return false
        return abs(view.across(point, depth) - detection.centerX) <= detection.width * 0.25f &&
            abs(view.down(point, depth) - detection.centerY) <= detection.height * 0.25f
    }

    internal fun relativePose(point: ArWorldPoint): LeafPose? {
        val pose = ArCoverageGrid.relativePose(point, view.position) ?: return null
        return LeafPose(
            pose.azimuthDegrees,
            pose.distanceMeters,
            leafRelative = true,
            elevationDegrees = pose.elevationDegrees,
        )
    }

    private fun project(): FloatArray {
        val result = FloatArray(cloud.size / STRIDE * 3)
        var used = 0
        for (i in 0..cloud.size - STRIDE step STRIDE) {
            if (cloud[i + 3] < MIN_CONFIDENCE) continue
            val point = ArWorldPoint(cloud[i], cloud[i + 1], cloud[i + 2])
            val depth = view.depth(point)
            if (depth !in MIN_METERS..MAX_METERS) continue
            result[used++] = view.across(point, depth)
            result[used++] = view.down(point, depth)
            result[used++] = depth
        }
        return result.copyOf(used)
    }

    companion object {
        private const val STRIDE = 4
        private const val MIN_CONFIDENCE = 0.2f
        private const val MIN_METERS = 0.15f
        private const val MAX_METERS = 3f
        private const val MIN_POINTS = 3
        private const val MAX_POINTS = 64
        private const val SPREAD_METERS = 0.04f

        /** Half of the box's middle 60 percent, which is nearly always leaf. */
        private const val CORE = 0.3f

        /** Render thread only, with the newest frame. No points is normal on a plain background. */
        internal fun capture(frame: Frame, view: ArCameraView): ArDepthSnapshot? = try {
            frame.acquirePointCloud().use { cloud ->
                val points = cloud.points
                val copy = FloatArray(points.remaining())
                points.get(copy)
                ArDepthSnapshot(view, copy)
            }
        } catch (_: Exception) {
            null
        }
    }
}
