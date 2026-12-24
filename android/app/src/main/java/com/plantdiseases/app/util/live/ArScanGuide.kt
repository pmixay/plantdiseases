package com.plantdiseases.app.util.live

import kotlin.math.abs

internal enum class ArDirection { FIND, TRACKING, RANGE, LEFT, RIGHT, HIGHER, LOWER, COVERED }

/** The walk around the plant. It guides the user and draws the rings, but no ring has to be full. */
internal data class ArProgress(
    val direction: ArDirection,
    val covered: Set<Int>,
    val total: Int,
    val current: Int?,
    val target: Int?,
)

/** Session-local only. World coordinates never go into the report or the confirmation request. */
internal class ArScanGuide {
    private val grid = ArCoverageGrid()
    private var anchored = false

    /** Do not mix 2D evidence or stale poses into a pass while acquiring or recovering tracking. */
    fun pose(anchor: ArPlantAnchor?, camera: ArWorldPoint?): LeafPose? {
        if (anchor == null || camera == null) return null
        val sector = grid.sectorFor(anchor, camera) ?: return null
        val relative = ArCoverageGrid.relativePose(anchor, camera) ?: return null
        return LeafPose(
            relative.azimuthDegrees,
            relative.distanceMeters,
            cameraSector = sector.index,
            elevationDegrees = relative.elevationDegrees,
        )
    }

    /** Before the automatic anchor there is only one thing to do: keep the plant in view. */
    fun observe(anchor: ArPlantAnchor?, camera: ArWorldPoint?, visible: Boolean): ArProgress {
        if (anchor != null) anchored = true
        if (!anchored) return status(ArDirection.FIND)
        if (anchor == null || camera == null) return status(ArDirection.TRACKING)
        val current = grid.sectorFor(anchor, camera) ?: return status(ArDirection.RANGE)
        if (!visible) return status(ArDirection.FIND, current.index)
        grid.observe(anchor, camera)
        val azimuth = ArCoverageGrid.relativePose(anchor, camera)?.azimuthDegrees
            ?: return status(ArDirection.TRACKING)
        val next = grid.nextUncovered(azimuth, current.heightBand)
            ?: return status(ArDirection.COVERED, current.index)
        // From the camera looking towards the anchor, increasing azimuth moves screen-left.
        val delta = (next.azimuthCenterDegrees - azimuth + 540f) % 360f - 180f
        val move = when {
            next.heightBand > current.heightBand && abs(delta) <= 30f -> ArDirection.HIGHER
            next.heightBand < current.heightBand && abs(delta) <= 30f -> ArDirection.LOWER
            delta > 0 -> ArDirection.LEFT
            else -> ArDirection.RIGHT
        }
        return status(move, current.index, next.index)
    }

    private fun status(direction: ArDirection, current: Int? = null, target: Int? = null) =
        ArProgress(direction, grid.coveredSectors, grid.totalSectors, current, target)
}
