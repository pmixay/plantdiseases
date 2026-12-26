package com.plantdiseases.app.util.live

/** A camera move in upright view units: scale about the view centre, then a shift. */
internal data class FrameShift(val dx: Float = 0f, val dy: Float = 0f, val scale: Float = 1f) {
    fun apply(box: Box): Box = Box(
        x(box.left),
        y(box.top),
        x(box.right),
        y(box.bottom),
    )

    fun then(next: FrameShift): FrameShift = FrameShift(
        dx * next.scale + next.dx,
        dy * next.scale + next.dy,
        scale * next.scale,
    )

    private fun x(value: Float) = 0.5f + (value - 0.5f) * scale + dx

    private fun y(value: Float) = 0.5f + (value - 0.5f) * scale + dy
}

/** Moves a leaf found in an earlier image to where it is on screen now. Null when it is out of view. */
internal fun interface BoxMotion {
    /** Called for every drawn leaf in onDraw. Must be quick and must not wait for the worker. */
    fun project(leaf: VisibleLeaf): Box?
}

/** The leaves of one detector update and the camera image they came from. */
internal class LeafUpdate(
    val detections: List<LeafDetection>,
    val timestampMs: Long,
    /** The camera move since the previous update. Null when unknown. */
    val shift: FrameShift? = null,
    val depth: ArDepthSnapshot? = null,
    val pose: LeafPose? = null,
    /** See [ArView.circle]. */
    val circle: Int = 0,
    /** A full-resolution still: every leaf in it may be inspected, not only the usual one or two. */
    val still: Boolean = false,
    /** 2D: the phone was upright when the image was taken. See [PhoneTilt]. */
    val upright: Boolean = false,
    /** Width of the image over its height, since a box is measured in parts of each. */
    val aspect: Float = 1f,
    /** 2D: which way the phone pointed. See [PhoneAim]. */
    val phone: PhoneView? = null,
) {
    /** From where the camera saw this leaf, or at least the plant. Null when nothing measured it. */
    fun poseOf(track: LeafTrack): LeafPose? =
        track.world?.let { depth?.relativePose(it) } ?: phone?.sight(track.box, aspect) ?: pose
}
