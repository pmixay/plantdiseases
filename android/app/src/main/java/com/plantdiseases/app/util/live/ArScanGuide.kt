package com.plantdiseases.app.util.live

/**
 * The one thing an AR pass asks for.
 *
 * [AIM] leaves are in view and the plant centre is being set. [TRACKING] ARCore does not know where
 * the phone is, a slow move helps. [RANGE] the phone is too close to the middle of the plant, too
 * far or right above it. [FIND] no leaf is in view. [LEFT] and [RIGHT] walk that way around the
 * plant. [COVERED] seen from every side. The centre is set without a button and height does not
 * count, so [RETRY], [HIGHER] and [LOWER] are no longer sent.
 */
internal enum class ArDirection { AIM, RETRY, TRACKING, RANGE, FIND, LEFT, RIGHT, HIGHER, LOWER, COVERED }

/**
 * Directions are numbered from 0 to [total] - 1 around the plant, as in [LeafPose.cameraSector].
 * [covered] were seen with leaves in view, [current] is where the phone is now and [target] is the
 * nearest one still missing. Both are null when unknown.
 */
internal data class ArProgress(
    val direction: ArDirection,
    val covered: Set<Int>,
    val total: Int,
    val current: Int?,
    val target: Int?,
) {
    val fraction get() = covered.size.toFloat() / total
    val needsAnchor get() = direction == ArDirection.AIM || direction == ArDirection.RETRY
    val sufficient get() = covered.size >= MIN_DIRECTIONS

    companion object {
        /** What a large plant needs. A plant by a wall can be seen from this many sides. */
        const val MIN_DIRECTIONS = 3
    }
}

/** Render thread only. World coordinates never go into the report or the confirmation request. */
internal class ArScanGuide {
    private val grid = ArCoverageGrid()
    private var target: Int? = null

    /** The plant centre was set anew, so the directions seen so far belong to another circle. */
    fun reset() {
        grid.clear()
        target = null
    }

    /** The camera's place around the plant. Null without a centre, without tracking or out of range. */
    fun pose(centre: ArWorldPoint?, camera: ArWorldPoint?): LeafPose? {
        if (centre == null || camera == null) return null
        val relative = ArCoverageGrid.relativePose(centre, camera) ?: return null
        val sector = ArCoverageGrid.sector(relative) ?: return null
        return LeafPose(relative.azimuthDegrees, relative.distanceMeters, cameraSector = sector)
    }

    /** [camera] is null while tracking is lost. [visible] is whether the detector sees a leaf now. */
    fun observe(centre: ArWorldPoint?, camera: ArWorldPoint?, visible: Boolean): ArProgress {
        if (camera == null) return status(ArDirection.TRACKING)
        if (centre == null) return status(if (visible) ArDirection.AIM else ArDirection.FIND)
        val here = pose(centre, camera) ?: return status(ArDirection.RANGE)
        val current = here.cameraSector ?: return status(ArDirection.RANGE)
        if (visible) grid.observe(current)
        val next = grid.nextUncovered(here.azimuthDegrees, target)
        target = next
        val direction = when {
            !visible -> ArDirection.FIND
            next == null -> ArDirection.COVERED
            // From the camera looking towards the plant, a growing azimuth is to the left.
            turn(here.azimuthDegrees, next) > 0f -> ArDirection.LEFT
            else -> ArDirection.RIGHT
        }
        return status(direction, current)
    }

    /** Signed degrees from the camera to the middle of a direction, between -180 and 180. */
    private fun turn(azimuthDegrees: Float, sector: Int): Float =
        (ArCoverageGrid.centreDegrees(sector) - azimuthDegrees + 540f) % 360f - 180f

    private fun status(direction: ArDirection, current: Int? = null) =
        ArProgress(direction, grid.covered, grid.totalSectors, current, target.takeIf { current != null })
}
