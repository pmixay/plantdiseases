package com.plantdiseases.app.util.live

import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneTiltTest {
    private val tilt = PhoneTilt()

    /** Leaned back so that its camera looks down by [down] degrees, or turned to the side by [side]. */
    private fun hold(down: Int = 0, side: Int = 0, timeMs: Long = 0L) {
        val back = Math.toRadians(down.toDouble()).toFloat()
        val roll = Math.toRadians(side.toDouble()).toFloat()
        tilt.add(9.8f * sin(roll), 9.8f * cos(roll) * cos(back), 9.8f * cos(roll) * sin(back), timeMs)
    }

    @Test
    fun oneAngleOf15DegreesCoversLookingDownAndHoldingSideways() {
        val poses = listOf(
            (0 to 0) to true,
            (14 to 0) to true,
            (16 to 0) to false,
            (-16 to 0) to false,
            (90 to 0) to false,
            (0 to 14) to true,
            (0 to -16) to false,
            (0 to 90) to false,
            (0 to 180) to false,
            // Neither is too much alone, both together are.
            (12 to 12) to false,
        )
        poses.forEachIndexed { index, (pose, upright) ->
            hold(pose.first, pose.second, index.toLong())
            assertEquals("$pose", upright, tilt.upright(index.toLong()))
        }
    }

    @Test
    fun anImageGetsTheTiltOfItsOwnTime() {
        assertFalse(tilt.upright(1_000L))
        hold(timeMs = 100L)
        hold(down = 60, timeMs = 200L)
        hold(timeMs = 300L)
        assertFalse("nothing was known yet", tilt.upright(99L))
        assertTrue(tilt.upright(199L))
        assertFalse(tilt.upright(299L))
        assertTrue(tilt.upright(5_000L))
    }

    @Test
    fun aReadingWithoutGravityIsNotUpright() {
        tilt.add(0f, 0f, 0f, 0L)
        assertFalse(tilt.upright(0L))
    }
}
