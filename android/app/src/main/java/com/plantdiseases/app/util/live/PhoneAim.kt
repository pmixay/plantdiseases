package com.plantdiseases.app.util.live

import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * Which way the phone points during a 2D pass. Together with a leaf's place in the picture it gives
 * the line of sight to that leaf. Turning the phone on the spot moves the leaf in the picture and
 * leaves the line as it is, and only a step around the leaf changes it. A phone without the sensor
 * never reports anything, and then nothing is claimed.
 */
internal class PhoneAim {
    private class Sample(val timeMs: Long, val w: Float, val x: Float, val y: Float, val z: Float)

    private val samples = ArrayDeque<Sample>()

    /** 1 is the main camera as it is. */
    @Volatile
    var zoom = 1f

    /** The phone's rotation as a unit quaternion, from its own axes to the ones of the room. */
    @Synchronized
    fun add(w: Float, x: Float, y: Float, z: Float, timeMs: Long) {
        if (samples.lastOrNull()?.let { timeMs - it.timeMs < STEP_MS } == true) return
        samples.addLast(Sample(timeMs, w, x, y, z))
        if (samples.size > MAX_SAMPLES) samples.removeFirst()
    }

    /** For the time an image was taken, or null when nothing was measured close to it. */
    @Synchronized
    fun at(timeMs: Long): PhoneView? {
        val near = samples.minByOrNull { distance(it.timeMs, timeMs) } ?: return null
        if (distance(near.timeMs, timeMs) > NEAR_MS) return null
        return PhoneView(near.w, near.x, near.y, near.z, zoom)
    }

    private fun distance(a: Long, b: Long) = if (a > b) a - b else b - a

    private companion object {
        const val STEP_MS = 15L
        const val NEAR_MS = 100L

        /** Two seconds. An image is judged long before that. */
        const val MAX_SAMPLES = 128
    }
}

/** How the phone was held for one image. */
internal class PhoneView(
    private val w: Float,
    private val x: Float,
    private val y: Float,
    private val z: Float,
    private val zoom: Float = 1f,
) {
    /**
     * From where the phone looks at a leaf. [aspect] is the width of the picture over its height. The
     * distance is unknown, so it stays the same and never counts as another view.
     */
    fun sight(box: Box, aspect: Float): LeafPose {
        // The picture fills the screen, so one of its sides is cut unless it has the camera's shape.
        val reach = LONG_SIDE * minOf(1f, CAMERA_ASPECT / aspect) / zoom
        val right = (box.centerX - 0.5f) * 2 * reach * aspect
        val up = (0.5f - box.centerY) * 2 * reach
        val length = sqrt(right * right + up * up + 1f)
        // The camera looks along -Z of the phone, and the leaf sees it from the other end of the line.
        val from = turn(-right / length, -up / length, 1f / length)
        return LeafPose(
            azimuthDegrees = degrees(atan2(from[1], from[0])),
            distanceMeters = 1f,
            leafRelative = true,
            elevationDegrees = degrees(asin(from[2].coerceIn(-1f, 1f))),
        )
    }

    private fun turn(a: Float, b: Float, c: Float): FloatArray {
        val i = y * c - z * b + w * a
        val j = z * a - x * c + w * b
        val k = x * b - y * a + w * c
        return floatArrayOf(a + 2 * (y * k - z * j), b + 2 * (z * i - x * k), c + 2 * (x * j - y * i))
    }

    private fun degrees(radians: Float) = (radians * 180 / PI).toFloat()

    private companion object {
        /** Half of the long side of a 4:3 picture at distance one. Main cameras see about 65 degrees there. */
        val LONG_SIDE = tan(32.5 * PI / 180).toFloat()
        const val CAMERA_ASPECT = 0.75f
    }
}
