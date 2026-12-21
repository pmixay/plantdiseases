package com.plantdiseases.app.util.live

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.floor
import kotlin.math.hypot

/** A world-space point from ARCore, expressed in metres. */
data class ArWorldPoint(val x: Float, val y: Float, val z: Float) {
    val finite: Boolean
        get() = x.isFinite() && y.isFinite() && z.isFinite()
}

/** The plant anchor and the camera use the same ARCore world coordinates. */
data class ArPlantAnchor(val point: ArWorldPoint)

/** A normalized camera/leaf relationship used by the evidence ledger. */
data class ArRelativePose(
    val azimuthDegrees: Float,
    val elevationDegrees: Float,
    val distanceMeters: Float,
) {
    val finite: Boolean
        get() = azimuthDegrees.isFinite() &&
            elevationDegrees.isFinite() &&
            distanceMeters.isFinite() &&
            distanceMeters > 0f
}

/** A discrete sector around the plant, suitable for coverage guidance. */
data class ArCoverageSector(
    val azimuthIndex: Int,
    val heightBand: Int,
    val azimuthCenterDegrees: Float,
    val azimuthSectorCount: Int = ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS,
) {
    val index: Int
        get() = heightBand * azimuthSectorCount + azimuthIndex
}

/**
 * Splits a plant's local space into horizontal sectors and height bands.
 *
 * This class is deliberately independent of ARCore classes. It makes the
 * coverage rule deterministic in JVM tests and lets a future ARCore renderer
 * feed it poses without coupling UI code to a specific SDK version.
 */
class ArCoverageGrid(
    val azimuthSectors: Int = DEFAULT_AZIMUTH_SECTORS,
    val heightBands: Int = DEFAULT_HEIGHT_BANDS,
    val minRadiusMeters: Float = 0.15f,
    val maxRadiusMeters: Float = 4f,
    val verticalRangeMeters: Float = 1.5f,
) {
    private val covered = linkedSetOf<Int>()

    init {
        require(azimuthSectors in 4..72)
        require(heightBands in 1..8)
        require(minRadiusMeters.isFinite() && minRadiusMeters > 0f)
        require(maxRadiusMeters.isFinite() && maxRadiusMeters > minRadiusMeters)
        require(verticalRangeMeters.isFinite() && verticalRangeMeters > 0f)
    }

    val totalSectors: Int
        get() = azimuthSectors * heightBands

    val coveredSectors: Set<Int>
        get() = covered.toSet()

    val coverageFraction: Float
        get() = covered.size.toFloat() / totalSectors

    fun clear() = covered.clear()

    /** Mark a valid leaf or camera observation and return its sector. */
    fun observe(anchor: ArPlantAnchor, point: ArWorldPoint): ArCoverageSector? =
        sectorFor(anchor, point)?.also { covered += it.index }

    fun sectorFor(anchor: ArPlantAnchor, point: ArWorldPoint): ArCoverageSector? {
        if (!anchor.point.finite || !point.finite) return null
        val dx = point.x - anchor.point.x
        val dz = point.z - anchor.point.z
        val radius = hypot(dx.toDouble(), dz.toDouble()).toFloat()
        if (!radius.isFinite() || radius !in minRadiusMeters..maxRadiusMeters) return null
        // The two height bands describe the plant's local vertical span. Do
        // not clamp a camera far above or below that span into an edge band,
        // because that would count coverage from an invalid pose.
        val relativeHeight = point.y - anchor.point.y
        if (!relativeHeight.isFinite() || abs(relativeHeight) > verticalRangeMeters) return null
        val azimuth = normalizeDegrees(Math.toDegrees(atan2(dx.toDouble(), -dz.toDouble())))
        val azimuthIndex = floor(azimuth / DEGREES_PER_TURN * azimuthSectors).toInt()
            .coerceIn(0, azimuthSectors - 1)
        val height = (relativeHeight / verticalRangeMeters + 1f) / 2f
        val heightBand = floor(height.coerceIn(0f, 0.999999f) * heightBands).toInt()
        return ArCoverageSector(
            azimuthIndex,
            heightBand,
            (azimuthIndex + 0.5f) * DEGREES_PER_TURN / azimuthSectors,
            azimuthSectors,
        )
    }

    /** Pick the nearest uncovered sector, preferring the current direction. */
    fun nextUncovered(currentAzimuthDegrees: Float? = null, currentHeightBand: Int? = null): ArCoverageSector? {
        if (covered.size == totalSectors) return null
        val currentAzimuth: Float? = currentAzimuthDegrees?.toDouble()?.let { normalizeDegrees(it) }
        val currentHeight = currentHeightBand?.coerceIn(0, heightBands - 1)
        val candidates: List<Pair<ArCoverageSector, Float>> = (0 until totalSectors)
            .map { index ->
                val band = index / azimuthSectors
                val azimuthIndex = index % azimuthSectors
                val center = (azimuthIndex + 0.5f) * DEGREES_PER_TURN / azimuthSectors
                val angularDistance = currentAzimuth?.let { circularDistance(it, center) } ?: 0f
                val heightDistance = if (currentHeight == null) 0 else kotlin.math.abs(band - currentHeight)
                ArCoverageSector(azimuthIndex, band, center, azimuthSectors) to
                    angularDistance + heightDistance * 30f
            }
            .filter { (sector, _) -> sector.index !in covered }
        return candidates
            .minWithOrNull(compareBy<Pair<ArCoverageSector, Float>> { it.second }.thenBy { it.first.index })
            ?.first
    }

    companion object {
        const val DEFAULT_AZIMUTH_SECTORS = 12
        const val DEFAULT_HEIGHT_BANDS = 2
        private const val DEGREES_PER_TURN = 360f

        fun relativePose(anchor: ArPlantAnchor, point: ArWorldPoint): ArRelativePose? {
            if (!anchor.point.finite || !point.finite) return null
            val dx = point.x - anchor.point.x
            val dy = point.y - anchor.point.y
            val dz = point.z - anchor.point.z
            val horizontal = hypot(dx.toDouble(), dz.toDouble())
            val distance = hypot(horizontal, dy.toDouble()).toFloat()
            if (!distance.isFinite() || distance <= 0f) return null
            return ArRelativePose(
                azimuthDegrees = normalizeDegrees(Math.toDegrees(atan2(dx.toDouble(), -dz.toDouble()))),
                elevationDegrees = Math.toDegrees(atan2(dy.toDouble(), horizontal)).toFloat(),
                distanceMeters = distance,
            )
        }

        private fun normalizeDegrees(value: Double): Float {
            val normalized = ((value % DEGREES_PER_TURN) + DEGREES_PER_TURN) % DEGREES_PER_TURN
            return normalized.toFloat()
        }

        private fun circularDistance(first: Float, second: Float): Float {
            val difference = kotlin.math.abs(first - second) % DEGREES_PER_TURN
            return minOf(difference, DEGREES_PER_TURN - difference)
        }
    }
}
