package com.plantdiseases.app.util.live

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot

/** Where the camera is as seen from a leaf or from the middle of the plant. */
internal class ArRelativePose(
    val azimuthDegrees: Float,
    val elevationDegrees: Float,
    val distanceMeters: Float,
)

/**
 * The directions a plant has been looked at from, in twelve sectors around it. Height is left out on
 * purpose: a person can walk along a plant, but nobody covers a second ring above it.
 */
internal class ArCoverageGrid {
    val totalSectors = DEFAULT_AZIMUTH_SECTORS

    /** Replaced, never changed, so it can be handed out as it is. */
    var covered: Set<Int> = emptySet()
        private set

    fun clear() {
        covered = emptySet()
    }

    fun observe(sector: Int) {
        if (sector !in covered) covered = covered + sector
    }

    /**
     * The nearest direction still missing. The [previous] answer stands until another one is clearly
     * nearer, so the arrow does not flip while the person is between two directions.
     */
    fun nextUncovered(azimuthDegrees: Float, previous: Int?): Int? {
        val nearest = (0 until totalSectors)
            .filter { it !in covered }
            .minByOrNull { circularDistance(azimuthDegrees, centreDegrees(it)) }
            ?: return null
        if (previous == null || previous in covered) return nearest
        val gain = circularDistance(azimuthDegrees, centreDegrees(previous)) -
            circularDistance(azimuthDegrees, centreDegrees(nearest))
        return if (gain > SWITCH_DEGREES) nearest else previous
    }

    companion object {
        const val DEFAULT_AZIMUTH_SECTORS = 12
        private const val DEGREES_PER_TURN = 360f
        private const val SECTOR_DEGREES = DEGREES_PER_TURN / DEFAULT_AZIMUTH_SECTORS
        private const val SWITCH_DEGREES = 20f
        private const val MIN_RADIUS_METERS = 0.12f
        private const val MAX_RADIUS_METERS = 4f

        /** Straight above or below the plant every small step changes the direction. */
        private const val MAX_ELEVATION_DEGREES = 70f

        fun centreDegrees(sector: Int): Float = (sector + 0.5f) * SECTOR_DEGREES

        /** Null when the direction means nothing: too close to the middle, too steep or too far. */
        fun sector(pose: ArRelativePose): Int? {
            val radius = pose.distanceMeters * cos(Math.toRadians(pose.elevationDegrees.toDouble())).toFloat()
            if (radius !in MIN_RADIUS_METERS..MAX_RADIUS_METERS) return null
            if (abs(pose.elevationDegrees) > MAX_ELEVATION_DEGREES) return null
            return (pose.azimuthDegrees / SECTOR_DEGREES).toInt().coerceIn(0, DEFAULT_AZIMUTH_SECTORS - 1)
        }

        fun relativePose(centre: ArWorldPoint, camera: ArWorldPoint): ArRelativePose? {
            val dx = (camera.x - centre.x).toDouble()
            val dy = (camera.y - centre.y).toDouble()
            val dz = (camera.z - centre.z).toDouble()
            val horizontal = hypot(dx, dz)
            val distance = hypot(horizontal, dy).toFloat()
            if (!distance.isFinite() || distance <= 0f) return null
            return ArRelativePose(
                azimuthDegrees = normalizeDegrees(Math.toDegrees(atan2(dx, -dz))),
                elevationDegrees = Math.toDegrees(atan2(dy, horizontal)).toFloat(),
                distanceMeters = distance,
            )
        }

        private fun normalizeDegrees(value: Double): Float =
            (((value % DEGREES_PER_TURN) + DEGREES_PER_TURN) % DEGREES_PER_TURN).toFloat()

        private fun circularDistance(first: Float, second: Float): Float {
            val difference = abs(first - second) % DEGREES_PER_TURN
            return minOf(difference, DEGREES_PER_TURN - difference)
        }
    }
}
