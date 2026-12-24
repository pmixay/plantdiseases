package com.plantdiseases.app.util.live

import com.google.ar.core.Coordinates2d
import com.google.ar.core.Frame
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.sqrt

/**
 * Immutable depth and calibration for one ARCore CPU frame. The native image is
 * released on the AR thread before the detector starts. No depth data leaves RAM.
 */
class ArDepthSnapshot internal constructor(
    private val width: Int,
    private val height: Int,
    private val samples: ShortArray,
    private val cameraToWorld: FloatArray,
    private val intrinsics: FloatArray,
    private val depthUv: FloatArray,
    private val rotation: Int,
) {
    internal fun position(box: Box): ArWorldPoint? {
        if (!box.valid) return null
        val cx = (box.left + box.right) / 2f
        val cy = (box.top + box.bottom) / 2f
        val distances = IntArray(9)
        var count = 0
        for (dy in -1..1) {
            for (dx in -1..1) {
                val (x, y) = raw(cx + dx * box.width * 0.12f, cy + dy * box.height * 0.12f)
                val u = depthUv[0] + x * (depthUv[2] - depthUv[0]) + y * (depthUv[4] - depthUv[0])
                val v = depthUv[1] + x * (depthUv[3] - depthUv[1]) + y * (depthUv[5] - depthUv[1])
                if (u !in 0f..<1f || v !in 0f..<1f) continue
                val mm = samples[(v * height).toInt() * width + (u * width).toInt()].toInt() and 0xffff
                if (mm in 200..3_000) distances[count++] = mm
            }
        }
        // Reject mixed depths at occlusion edges. The median resists an isolated outlier.
        if (count < 7) return null
        distances.sort(0, count)
        val median = distances[count / 2]
        if (distances[count - 2] - distances[1] > 35) return null
        val (x, y) = raw(cx, cy)
        val z = median * 0.001f
        val localX = (x - intrinsics[2]) * z / intrinsics[0]
        val localY = (intrinsics[3] - y) * z / intrinsics[1]
        val m = cameraToWorld

        // ARCore's optical axis points along local -Z. Depth is axial distance.
        fun axis(i: Int) = m[i] * localX + m[i + 4] * localY - m[i + 8] * z + m[i + 12]
        return ArWorldPoint(axis(0), axis(1), axis(2)).takeIf { it.finite }
    }

    /** Test the old centre in the current camera image, in the same coordinates as the detector. */
    internal fun reprojectsInside(point: ArWorldPoint, detection: Box): Boolean {
        val (u, v) = project(point) ?: return false
        return abs(u - (detection.left + detection.right) / 2f) <= detection.width * 0.25f &&
            abs(v - (detection.top + detection.bottom) / 2f) <= detection.height * 0.25f
    }

    /** Where a point in space lies in the upright image, normalized. Null behind the camera. */
    internal fun project(point: ArWorldPoint): Pair<Float, Float>? {
        val m = cameraToWorld
        val x = point.x - m[12]
        val y = point.y - m[13]
        val z = point.z - m[14]
        fun dot(i: Int) = m[i] * x + m[i + 1] * y + m[i + 2] * z
        val depth = -dot(8)
        if (!point.finite || depth <= 0f) return null
        val rawX = intrinsics[2] + dot(0) * intrinsics[0] / depth
        val rawY = intrinsics[3] - dot(4) * intrinsics[1] / depth
        return when (rotation) {
            90 -> 1f - rawY to rawX
            180 -> 1f - rawX to 1f - rawY
            270 -> rawY to 1f - rawX
            else -> rawX to rawY
        }
    }

    internal fun relativePose(point: ArWorldPoint): LeafPose? {
        val camera = ArWorldPoint(cameraToWorld[12], cameraToWorld[13], cameraToWorld[14])
        val pose = ArCoverageGrid.relativePose(ArPlantAnchor(point), camera) ?: return null
        return LeafPose(pose.azimuthDegrees, pose.distanceMeters, leafRelative = true, elevationDegrees = pose.elevationDegrees)
    }

    private fun raw(u: Float, v: Float): Pair<Float, Float> = when (rotation) {
        90 -> v to 1f - u
        180 -> 1f - u to 1f - v
        270 -> 1f - v to u
        else -> u to v
    }

    companion object {
        /** Lack of depth is normal during warmup or on a device with no depth support. */
        fun capture(frame: Frame, rotationDegrees: Float): ArDepthSnapshot? = try {
            frame.acquireDepthImage16Bits().use { image ->
                val width = image.width
                val height = image.height
                if (width !in 1..1024 || height !in 1..1024) return null
                val plane = image.planes.single()
                val buffer = plane.buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
                val data = ShortArray(width * height)
                for (y in 0 until height) {
                    val offset = buffer.position() + y * plane.rowStride
                    for (x in 0 until width) data[y * width + x] = buffer.getShort(offset + x * plane.pixelStride)
                }
                val camera = frame.camera
                val lens = camera.imageIntrinsics
                val dims = lens.imageDimensions
                val w = dims[0].toFloat()
                val h = dims[1].toFloat()
                val point = lens.principalPoint
                val focal = lens.focalLength
                val projection = floatArrayOf(focal[0] / w, focal[1] / h, point[0] / w, point[1] / h)
                if (projection.any { !it.isFinite() } || projection[0] <= 0f || projection[1] <= 0f) return null
                val pose = FloatArray(16)
                camera.pose.toMatrix(pose, 0)
                val uv = FloatArray(6)
                frame.transformCoordinates2d(
                    Coordinates2d.IMAGE_PIXELS,
                    floatArrayOf(0f, 0f, w, 0f, 0f, h),
                    Coordinates2d.TEXTURE_NORMALIZED,
                    uv,
                )
                ArDepthSnapshot(width, height, data, pose, projection, uv, rotationDegrees.toInt())
            }
        } catch (_: Exception) {
            null
        }
    }
}

internal fun ArWorldPoint.distanceTo(other: ArWorldPoint): Float {
    val dx = x - other.x
    val dy = y - other.y
    val dz = z - other.z
    return sqrt(dx * dx + dy * dy + dz * dz)
}
