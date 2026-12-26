package com.plantdiseases.app.util.live

import android.graphics.Rect
import com.google.ar.core.Coordinates2d
import com.google.ar.core.Frame
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The part of ARCore's CPU image that is on screen, and the clockwise turn in degrees that makes it
 * upright. Both come from ARCore's own mapping between the view and the image, which already knows
 * the sensor, the display rotation and the shape of the view.
 */
internal class ArImageCrop private constructor(val rect: Rect, val rotation: Int) {
    companion object {
        private val VIEW_CORNERS = floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f)

        /** Render thread only, with the newest frame, whenever the display geometry changed. */
        fun of(frame: Frame): ArImageCrop? {
            val corners = FloatArray(VIEW_CORNERS.size)
            frame.transformCoordinates2d(Coordinates2d.VIEW_NORMALIZED, VIEW_CORNERS, Coordinates2d.IMAGE_PIXELS, corners)
            val size = frame.camera.imageIntrinsics.imageDimensions
            return of(corners, size[0], size[1])
        }

        /** [corners] are the view's top left, top right and bottom left corners in image pixels. */
        internal fun of(corners: FloatArray, width: Int, height: Int): ArImageCrop? {
            if (corners.any { !it.isFinite() }) return null
            val rightX = corners[2] - corners[0]
            val rightY = corners[3] - corners[1]
            val downX = corners[4] - corners[0]
            val downY = corners[5] - corners[1]
            val rotation = when {
                abs(rightX) >= abs(rightY) -> if (rightX > 0f) 0 else 180
                rightY < 0f -> 90
                else -> 270
            }
            val left = corners[0] + min(rightX, 0f) + min(downX, 0f)
            val top = corners[1] + min(rightY, 0f) + min(downY, 0f)
            val right = corners[0] + max(rightX, 0f) + max(downX, 0f)
            val bottom = corners[1] + max(rightY, 0f) + max(downY, 0f)
            // Even edges keep the crop on whole chroma samples.
            val rect = Rect(
                even(left).coerceAtLeast(0),
                even(top).coerceAtLeast(0),
                even(right).coerceAtMost(width),
                even(bottom).coerceAtMost(height),
            )
            return if (rect.width() > 0 && rect.height() > 0) ArImageCrop(rect, rotation) else null
        }

        private fun even(value: Float): Int = (value / 2f).roundToInt() * 2
    }
}
