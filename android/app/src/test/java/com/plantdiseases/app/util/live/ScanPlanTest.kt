package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScanPlanTest {
    private val plan = ScanPlan()

    private fun see(
        now: Long,
        counted: Int,
        collected: Int,
        open: Int = counted - collected.coerceAtMost(counted),
        gained: Boolean = false,
        direction: Int? = null,
    ) = plan.update(
        PlanUpdate(
            now = now,
            visible = counted,
            counted = counted,
            open = open,
            collected = collected,
            gained = gained,
            direction = direction,
            ar = direction != null,
        ),
    )

    @Test
    fun theGoalIsWhatWasSeenTogetherUpToEight() {
        see(0L, 40, 0)
        assertEquals(8, plan.goal)
        see(2_999L, 5, 0)
        assertEquals(8, plan.goal)
        see(3_000L, 5, 0)
        assertEquals(5, plan.goal)
        see(3_100L, 6, 0)
        assertEquals(6, plan.goal)
    }

    @Test
    fun theGoalNeverFallsBelowTheCollectedLeavesAndKeepsAPlaceForAnOpenOne() {
        see(0L, 5, 5, gained = true)
        see(9_000L, 1, 5, open = 0)
        assertEquals(5, plan.goal)
        see(9_100L, 1, 5, open = 1)
        assertEquals(6, plan.goal)
        see(9_200L, 0, 5, open = 0)
        assertEquals(6, plan.goal)
        see(12_300L, 0, 5, open = 0)
        assertEquals(5, plan.goal)
    }

    @Test
    fun nothingEndsWithoutALeafInViewAndOneCollected() {
        for (time in 0L..30_000L step 100L) see(time, 3, 0)
        assertFalse(plan.complete)
        val empty = ScanPlan()
        for (time in 0L..30_000L step 100L) empty.update(PlanUpdate(time, 0, 0, 0, 2))
        assertFalse(empty.complete)
    }

    @Test
    fun eightLeavesEndThePassAtOnceAndASmallGoalAfterAMoment() {
        see(0L, 12, 0)
        see(100L, 12, 7, gained = true)
        assertFalse(plan.complete)
        see(200L, 12, 8, gained = true)
        assertTrue(plan.complete)
        val small = ScanPlan()
        small.update(PlanUpdate(0L, 3, 3, 3, 0))
        small.update(PlanUpdate(1_000L, 3, 3, 0, 3, gained = true))
        small.update(PlanUpdate(2_900L, 3, 3, 0, 3))
        assertFalse(small.complete)
        small.update(PlanUpdate(3_000L, 3, 3, 0, 3))
        assertTrue(small.complete)
    }

    @Test
    fun missingSidesHoldThePassBackWhileTheyComeIn() {
        see(0L, 12, 0)
        plan.update(PlanUpdate(100L, 12, 12, 4, 8, gained = true, partial = 8))
        assertFalse(plan.complete)
        for (time in 200L..9_000L step 100L) plan.update(PlanUpdate(time, 12, 12, 4, 8, partial = 8))
        // Another side is progress, and the patience starts anew.
        plan.update(PlanUpdate(9_100L, 12, 12, 4, 8, gained = true, partial = 1))
        for (time in 9_200L..19_000L step 100L) plan.update(PlanUpdate(time, 12, 12, 4, 8, partial = 1))
        assertFalse(plan.complete)
        plan.update(PlanUpdate(19_100L, 12, 12, 4, 8, partial = 1))
        assertTrue(plan.complete)
        val quick = ScanPlan()
        quick.update(PlanUpdate(0L, 12, 12, 4, 8, gained = true, partial = 1))
        quick.update(PlanUpdate(100L, 12, 12, 4, 8, gained = true))
        assertTrue(quick.complete)
    }

    @Test
    fun aLeafNobodyLookedAtYetHoldsAFullPassBack() {
        see(0L, 12, 0)
        plan.update(PlanUpdate(100L, 12, 12, 4, 8, gained = true, unseen = 2))
        assertFalse(plan.complete)
        plan.update(PlanUpdate(200L, 12, 12, 4, 8))
        assertTrue(plan.complete)
    }

    @Test
    fun oneOrTwoLeavesLeaveTimeToShowTheNextOne() {
        see(0L, 2, 0)
        see(1_000L, 2, 2, gained = true)
        for (time in 1_100L..4_900L step 100L) see(time, 2, 2)
        assertFalse(plan.complete)
        see(5_000L, 2, 2)
        assertTrue(plan.complete)
    }

    @Test
    fun aSecondLeafThatWasOnlyGlimpsedDoesNotHoldThePassForEver() {
        see(0L, 2, 0)
        see(1_000L, 2, 1, open = 0, gained = true)
        for (time in 1_100L..4_900L step 100L) see(time, 1, 1)
        assertFalse(plan.complete)
        see(5_000L, 1, 1)
        assertTrue(plan.complete)
        // One of the two is in view and cannot be photographed.
        val stuck = ScanPlan()
        stuck.update(PlanUpdate(0L, 2, 2, 1, 1, gained = true))
        for (time in 100L..9_900L step 100L) stuck.update(PlanUpdate(time, 2, 2, 1, 1))
        assertFalse(stuck.complete)
        stuck.update(PlanUpdate(10_000L, 2, 2, 1, 1))
        assertTrue(stuck.complete)
    }

    @Test
    fun aNewCentreStartsTheDirectionsAgain() {
        for (sector in 0..2) see(sector * 100L, 12, 4, direction = sector)
        assertEquals(4, plan.room(4))
        plan.update(PlanUpdate(300L, 12, 12, 8, 4, direction = 5, circle = 1, ar = true))
        assertEquals(0, plan.room(4))
        assertTrue(plan.wantsMove(4))
    }

    @Test
    fun aLeafThatAppearsLaterStartsTheQuietTimeAgain() {
        see(0L, 3, 0)
        see(100L, 3, 3, gained = true)
        plan.update(PlanUpdate(1_000L, 4, 3, 0, 3, rest = true, appeared = true))
        for (time in 1_100L..4_900L step 100L) see(time, 3, 3)
        assertFalse(plan.complete)
        see(5_000L, 3, 3)
        assertTrue(plan.complete)
    }

    @Test
    fun anOpenLeafHoldsThePassBackOnlyWhileItIsWorthIt() {
        see(0L, 4, 0)
        see(100L, 4, 3, gained = true)
        for (time in 200L..10_000L step 100L) see(time, 4, 3)
        assertFalse(plan.complete)
        see(10_100L, 4, 3)
        assertTrue(plan.complete)
    }

    @Test
    fun aTappedLeafGetsMoreTime() {
        see(0L, 4, 0)
        see(100L, 4, 3, gained = true)
        for (time in 200L..25_000L step 100L) {
            plan.update(PlanUpdate(time, 4, 4, 1, 3, tapped = true))
        }
        assertFalse(plan.complete)
        plan.update(PlanUpdate(25_100L, 4, 4, 1, 3, tapped = true))
        assertTrue(plan.complete)
    }

    @Test
    fun aLargePlantInArFillsItsPlacesFromThreeDirections() {
        see(0L, 12, 0, direction = 0)
        assertEquals(4, plan.room(0))
        assertFalse(plan.wantsMove(3))
        assertTrue(plan.wantsMove(4))
        see(100L, 12, 4, gained = true, direction = 1)
        assertEquals(2, plan.room(4))
        see(200L, 12, 6, gained = true, direction = 1)
        assertTrue(plan.wantsMove(6))
        see(300L, 12, 6, direction = 2)
        assertFalse(plan.wantsMove(6))
        assertEquals(2, plan.room(6))
        see(400L, 12, 8, gained = true, direction = 2)
        assertTrue(plan.complete)
    }

    @Test
    fun aPersonWhoCannotWalkAroundIsNotHeldBack() {
        see(0L, 12, 0, direction = 0)
        see(100L, 12, 4, gained = true, direction = 0)
        for (time in 200L..6_000L step 100L) see(time, 12, 4, direction = 0)
        assertEquals(0, plan.room(4))
        see(6_100L, 12, 4, direction = 0)
        assertEquals(4, plan.room(4))
        see(6_200L, 12, 8, gained = true, direction = 0)
        assertTrue(plan.complete)
    }

    @Test
    fun aSmallPlantInArHasNoDirectionRule() {
        see(0L, 3, 0, direction = 0)
        assertEquals(8, plan.room(0))
        see(1_000L, 3, 3, gained = true, direction = 0)
        see(3_000L, 3, 3, direction = 0)
        assertTrue(plan.complete)
    }

    private fun leaf(x: Float, y: Float) = Box(x, y, x + 0.1f, y + 0.1f)

    @Test
    fun aThirdWithFourPhotosWaitsForTheOthers() {
        // Five leaves at the top, two at the bottom.
        val boxes = (1..5).associateWith { leaf(it * 0.12f, 0.1f) } + (6..7).associateWith { leaf(it * 0.1f, 0.8f) }
        val spread = LeafSpread(boxes, collected = setOf(1, 2, 3), waiting = setOf(4, 5, 6))
        assertFalse(spread.waits(5))
        spread.tried(4, collected = true)
        assertTrue(spread.waits(5))
        assertFalse(spread.waits(6))
        // Whatever came of the last leaf below, nobody waits for it any longer.
        spread.tried(6, collected = false)
        assertFalse(spread.waits(5))
    }

    @Test
    fun thirdsFollowThePlantAndAFlatRowIsSplitFromTheLeft() {
        val column = mapOf(1 to leaf(0f, 0.1f), 2 to leaf(0f, 0.2f), 3 to leaf(0f, 0.3f))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), LeafSpread.split(column))
        val row = mapOf(1 to leaf(0.4f, 0.3f), 2 to leaf(0.6f, 0.3f), 3 to leaf(0.8f, 0.3f))
        assertEquals(mapOf(1 to 0, 2 to 1, 3 to 2), LeafSpread.split(row))
        assertEquals(mapOf(1 to 0), LeafSpread.split(mapOf(1 to leaf(0f, 0f))))
        assertTrue(LeafSpread.split(emptyMap()).isEmpty())
    }
}
