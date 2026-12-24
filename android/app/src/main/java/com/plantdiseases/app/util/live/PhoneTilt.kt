package com.plantdiseases.app.util.live

import kotlin.math.sqrt

/**
 * How the phone was held during a 2D pass. Up in the picture is up on the plant only while the phone
 * is upright. When it looks down, the leaves at the bottom of the picture are the near ones, and when
 * it is held sideways, they are the ones on the left or on the right.
 */
internal class PhoneTilt {
    /** Since when the phone was upright or not, the oldest first. */
    private val changes = ArrayDeque<Pair<Long, Boolean>>()

    /** Gravity as Android gives it for a phone in portrait: to the right, to the top and out of the screen. */
    @Synchronized
    fun add(x: Float, y: Float, z: Float, timeMs: Long) {
        // One angle covers both, looking down and holding it sideways.
        val upright = y > 0f && y >= sqrt(x * x + y * y + z * z) * LEAST_COSINE
        if (changes.lastOrNull()?.second == upright) return
        changes.addLast(timeMs to upright)
        if (changes.size > MAX_CHANGES) changes.removeFirst()
    }

    /** For the time an image was taken. False while nothing is known, as on a phone without the sensor. */
    @Synchronized
    fun upright(timeMs: Long): Boolean = changes.lastOrNull { it.first <= timeMs }?.second == true

    private companion object {
        /** The cosine of 15 degrees. From higher up, a flat plant looks taller than one of its leaves is long. */
        const val LEAST_COSINE = 0.9659f

        /** Several seconds of a phone that sways about the limit. An image is judged long before that. */
        const val MAX_CHANGES = 64
    }
}
