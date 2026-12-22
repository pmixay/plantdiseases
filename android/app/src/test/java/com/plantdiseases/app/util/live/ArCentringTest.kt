package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArCentringTest {
    private val centring = ArCentring()
    private val view = ArViews.at(0L)

    private fun spot(u: Float, meters: Float?) = ArSpot(u, 0.5f, meters, 0.4f)

    /** Runs camera frames and returns the first time the centre may be measured. */
    private fun firstDue(from: Long, until: Long, centred: Boolean = false): Long? =
        (from..until step 33L).firstOrNull { centring.due(it, ready = true, centred = centred) }

    @Test
    fun leavesHaveToBeInViewForASecond() {
        val due = checkNotNull(firstDue(5_000L, 8_000L))
        assertTrue(due - 5_000L in 1_000L..1_050L)
        assertFalse(centring.due(due + 33L, ready = true, centred = false))
        assertTrue(centring.due(due + 300L, ready = true, centred = false))
    }

    @Test
    fun aShortDropoutDoesNotStartTheSecondAgainButALongOneDoes() {
        assertNull(firstDue(5_000L, 5_700L))
        assertFalse(centring.due(5_900L, ready = false, centred = false))
        assertNotNull(firstDue(5_950L, 6_100L))
        centring.restart()
        assertNull(firstDue(7_000L, 7_700L))
        assertFalse(centring.due(8_200L, ready = false, centred = false))
        assertNull(firstDue(8_250L, 9_200L))
    }

    @Test
    fun theCentreIsTheMedianOfTheLeaves() {
        val leaves = listOf(spot(0.4f, 0.5f), spot(0.5f, 0.55f), spot(0.7f, 2.8f), spot(0.45f, null))
        val centre = checkNotNull(centring.choose(1_000L, view, leaves, asked = false))
        assertEquals(0.55f, view.depth(centre), 1e-4f)
        assertEquals(0.5f, view.across(centre, 0.55f), 1e-4f)
        // Measured, so it stays.
        assertNull(firstDue(1_000L, 20_000L, centred = true))
    }

    @Test
    fun withoutADistanceItWaitsAndThenGuessesUntilOneIsMeasured() {
        val start = 5_000L
        firstDue(start, start + 1_100L)
        val unknown = listOf(spot(0.4f, null), spot(0.6f, null))
        assertNull(centring.choose(start + 1_100L, view, unknown, asked = false))
        val guess = checkNotNull(centring.choose(start + 2_600L, view, unknown, asked = false))
        assertEquals(0.4f, view.depth(guess), 1e-4f)
        // The guess stays open for a correction, but another guess is not one.
        assertNotNull(firstDue(start + 2_600L, start + 3_000L, centred = true))
        assertNull(centring.choose(start + 3_000L, view, unknown, asked = false))
        val measured = listOf(spot(0.4f, 0.8f), spot(0.6f, 0.9f))
        assertEquals(0.9f, view.depth(checkNotNull(centring.choose(start + 3_300L, view, measured, asked = false))), 1e-4f)
        assertNull(firstDue(start + 3_400L, start + 9_000L, centred = true))
    }

    @Test
    fun aPersonWhoAsksDoesNotWait() {
        assertNotNull(centring.choose(0L, view, listOf(spot(0.5f, null)), asked = true))
        assertNull(centring.choose(0L, view, emptyList(), asked = true))
    }
}
