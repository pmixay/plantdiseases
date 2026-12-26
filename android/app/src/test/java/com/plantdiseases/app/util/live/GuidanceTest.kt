package com.plantdiseases.app.util.live

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class GuidanceTest {
    private val sharp = Quality(160, 50.0, 0.5f)

    @Test
    fun previewAndCropShareLightingBoundaries() {
        assertEquals(Hint.MORE_LIGHT, Guidance.lightingHint(44f / 255f))
        assertNull(Guidance.lightingHint(45f / 255f))
        assertNull(Guidance.lightingHint(225f / 255f))
        assertEquals(Hint.REDUCE_GLARE, Guidance.lightingHint(226f / 255f))
        for (luma in 0..255) {
            val exposure = luma / 255f
            assertEquals(Guidance.lightingHint(exposure) == null, sharp.copy(exposure = exposure).usable)
        }
    }

    @Test
    fun aLooksProblemIsLightThenSizeThenSharpness() {
        assertNull(sharp.problem)
        assertEquals(Hint.MORE_LIGHT, sharp.copy(cropShortSidePx = 10, exposure = 0.01f).problem)
        assertEquals(Hint.CLOSER, sharp.copy(cropShortSidePx = 159, blurVariance = 1.0).problem)
        assertEquals(Hint.HOLD_STILL, sharp.copy(blurVariance = 49.999).problem)
        assertEquals(Hint.HOLD_STILL, sharp.copy(blurVariance = Double.NaN).problem)
    }

    @Test
    fun theTappedLeafComesFirst() {
        val others = listOf(LeafSight(1, 0.5f, Hint.CLOSER), LeafSight(2, 0.4f, Hint.CLOSER))
        fun tapped(problem: Hint?, whole: Boolean = true) =
            Guidance.advise(others + LeafSight(3, 0.1f, problem, whole, locked = true), still = true, move = true)
        assertEquals(Advice(Hint.HOLD_LEAF, 3), tapped(null))
        assertEquals(Advice(Hint.HOLD_STILL, 3), tapped(Hint.HOLD_STILL))
        assertEquals(Advice(Hint.FIT_LEAF, 3), tapped(null, whole = false))
        val collected = LeafSight(3, 0.1f, collected = true, locked = true)
        assertEquals(Advice(Hint.CLOSER, 1), Guidance.advise(others + collected))
    }

    @Test
    fun aStepToTheSideForLeavesThatNeedAnotherOne() {
        val partial = LeafSight(1, 0.5f, collected = true, partial = true)
        val sick = LeafSight(2, 0.2f, collected = true, partial = true, suspicious = true)
        val far = LeafSight(3, 0.1f, Hint.CLOSER)
        assertEquals(Advice(Hint.MOVE_ASIDE, 2), Guidance.advise(listOf(partial, sick, far)))
        assertEquals(Advice(Hint.MOVE_ASIDE, 1), Guidance.advise(listOf(partial.copy(locked = true), sick)))
        // The mark stays where it is among leaves that matter alike.
        val other = partial.copy(id = 4, size = 0.3f)
        assertEquals(Advice(Hint.MOVE_ASIDE, 4), Guidance.advise(listOf(partial, other), held = 4))
        // A leaf that can be taken at once goes first, and so do several that cannot be taken yet.
        assertEquals(Advice(Hint.KEEP_GOING), Guidance.advise(listOf(partial, LeafSight(5, 0.3f))))
        assertEquals(Hint.CLOSER, Guidance.advise(listOf(partial, far, far.copy(id = 6))).hint)
    }

    @Test
    fun aLeafOutOfViewIsAskedForWhenNothingElseIsLeft() {
        val done = LeafSight(1, 0.5f, collected = true)
        assertEquals(Advice(Hint.GO_BACK), Guidance.advise(listOf(done), away = true))
        assertEquals(Advice(Hint.KEEP_GOING), Guidance.advise(listOf(done, LeafSight(2, 0.3f)), away = true))
        assertEquals(Advice(Hint.FIND_LEAVES), Guidance.advise(emptyList(), away = true))
    }

    @Test
    fun oneStepAtATimeForAWholePlant() {
        val done = LeafSight(1, 0.5f, collected = true)
        val open = LeafSight(2, 0.3f)
        val cut = LeafSight(3, 0.9f, whole = false)
        assertEquals(Advice(Hint.FIND_LEAVES), Guidance.advise(emptyList()))
        assertEquals(Advice(Hint.MOVE_AROUND), Guidance.advise(listOf(done, open), move = true, still = true))
        assertEquals(Advice(Hint.HOLD_FOR_PHOTO), Guidance.advise(listOf(done, open), still = true))
        assertEquals(Advice(Hint.KEEP_GOING), Guidance.advise(listOf(done, open, cut)))
        assertEquals(Advice(Hint.SHOW_MORE), Guidance.advise(listOf(done, cut)))
        assertEquals(Advice(Hint.SHOW_MORE), Guidance.advise(listOf(done)))
        assertEquals(Advice(Hint.FIT_LEAF, 3), Guidance.advise(listOf(cut)))
    }

    @Test
    fun theProblemMostLeavesShareIsShownOnOneOfThem() {
        val leaves = listOf(
            LeafSight(1, 0.5f, Hint.HOLD_STILL),
            LeafSight(2, 0.2f, Hint.CLOSER),
            LeafSight(3, 0.3f, Hint.CLOSER),
        )
        assertEquals(Advice(Hint.CLOSER, 3), Guidance.advise(leaves))
        assertEquals(Advice(Hint.CLOSER, 2), Guidance.advise(leaves, held = 2))
        assertEquals(Advice(Hint.CLOSER, 3), Guidance.advise(leaves, held = 1))
    }

    @Test
    fun adviceThatDidNotHelpIsReplacedByAnotherWay() {
        fun late(problem: Hint, zoom: Boolean = true) =
            Guidance.advise(listOf(LeafSight(1, 0.5f, problem)), patient = false, zoom = zoom).hint
        assertEquals(Hint.ZOOM_IN, late(Hint.CLOSER))
        assertEquals(Hint.CLOSER, late(Hint.CLOSER, zoom = false))
        assertEquals(Hint.TRY_ANGLE, late(Hint.HOLD_STILL))
        assertEquals(Hint.MORE_LIGHT, late(Hint.MORE_LIGHT))
    }

    @Test
    fun anInstructionStaysLongEnoughToBeRead() {
        val hold = AdviceHold()
        val closer = Advice(Hint.CLOSER, 1)
        val still = Advice(Hint.HOLD_STILL, 1)
        assertEquals(closer, hold.next(closer, 0L))
        assertEquals(closer, hold.next(still, 1_199L))
        assertEquals(still, hold.next(still, 1_200L))
        assertEquals(still, hold.next(closer, 1_300L))
        assertEquals(Advice(Hint.DONE), hold.next(Advice(Hint.DONE), 1_300L, urgent = true))
        assertEquals(Hint.DONE, hold.shown?.hint)
    }
}
