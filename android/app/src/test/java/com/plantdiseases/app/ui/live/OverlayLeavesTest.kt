package com.plantdiseases.app.ui.live

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.BoxMotion
import com.plantdiseases.app.util.live.VisibleLeaf
import org.junit.Test

class OverlayLeavesTest {
    private val still = BoxMotion { it.box }
    private val leaves = OverlayLeaves()

    private fun leaf(id: Int, left: Float, size: Float = 0.2f) = VisibleLeaf(id, Box(left, 0.4f, left + size, 0.4f + size), seenMs = 0L)

    private fun left(motion: BoxMotion, now: Long): Float {
        leaves[0].place(motion, now)
        return leaves[0].shown[0]
    }

    @Test
    fun anOutlineFollowsTheCameraWithoutDelay() {
        leaves.update(listOf(leaf(1, 0.2f)), still, 0L)
        val moved = BoxMotion { it.box.copy(left = it.box.left + 0.1f) }
        assertThat(left(moved, 500L)).isWithin(TINY).of(0.3f)
    }

    @Test
    fun aNewDetectionIsReachedWithinEightyMilliseconds() {
        leaves.update(listOf(leaf(1, 0.2f)), still, 0L)
        leaves.update(listOf(leaf(1, 0.3f)), still, 1_000L)
        assertThat(left(still, 1_000L)).isWithin(TINY).of(0.2f)
        assertThat(left(still, 1_040L)).isWithin(TINY).of(0.275f)
        assertThat(left(still, 1_080L)).isWithin(TINY).of(0.3f)
    }

    @Test
    fun aLostLeafFadesAndOneThatComesBackStays() {
        leaves.update(listOf(leaf(1, 0.2f)), still, 0L)
        leaves.update(emptyList(), still, 1_000L)
        leaves.prune(1_075L)
        assertThat(leaves[0].alpha(1_075L)).isWithin(TINY).of(0.5f)
        leaves.update(listOf(leaf(1, 0.2f)), still, 1_100L)
        leaves.prune(2_000L)
        assertThat(leaves[0].alpha(2_000L)).isEqualTo(1f)

        leaves.update(emptyList(), still, 3_000L)
        leaves.prune(3_150L)
        assertThat(leaves.size).isEqualTo(0)
    }

    @Test
    fun theMarkPopsWhenALeafIsCollectedAndWithEveryFurtherSide() {
        val taken = leaf(1, 0.2f).copy(collected = true, partial = true, sides = 1)
        leaves.update(listOf(leaf(1, 0.2f)), still, 0L)
        leaves.update(listOf(taken), still, 1_000L)
        assertThat(leaves[0].checkScale(1_000L)).isNotEqualTo(leaves[0].checkScale(3_000L))
        val settled = leaves[0].checkScale(3_000L)
        leaves.update(listOf(taken), still, 4_000L)
        assertThat(leaves[0].checkScale(4_000L)).isEqualTo(settled)
        leaves.update(listOf(taken.copy(sides = 2)), still, 5_000L)
        assertThat(leaves[0].checkScale(5_000L)).isNotEqualTo(settled)
    }

    @Test
    fun aLeafOutOfViewIsNeitherDrawnNorTapped() {
        leaves.update(listOf(leaf(1, 0.2f)), still, 0L)
        assertThat(leaves[0].place({ null }, 100L)).isFalse()
        assertThat(leaves[0].inView).isFalse()
        assertThat(leaves.hit(0.3f, 0.5f, 0f, 0f, null)).isNull()
    }

    @Test
    fun aTapTakesTheSmallestLeafAndASecondTapTheSameOne() {
        leaves.update(listOf(leaf(1, 0.1f, 0.5f), leaf(2, 0.2f), leaf(3, 0.8f, 0.1f)), still, 0L)
        assertThat(leaves.hit(0.3f, 0.5f, 0f, 0f, null)).isEqualTo(2)
        assertThat(leaves.hit(0.3f, 0.5f, 0f, 0f, 1)).isEqualTo(1)
        // Next to a leaf counts, unless the finger is on another one.
        assertThat(leaves.hit(0.77f, 0.45f, 0.05f, 0.05f, null)).isEqualTo(3)
        assertThat(leaves.hit(0.58f, 0.45f, 0.25f, 0.05f, null)).isEqualTo(1)
        assertThat(leaves.hit(0.5f, 0.1f, 0.05f, 0.05f, null)).isNull()
    }

    @Test
    fun theCheckMarkPopsOnceAndEndsAtItsSize() {
        leaves.update(listOf(leaf(1, 0.2f)), still, 1_000L)
        leaves.update(listOf(leaf(1, 0.2f).copy(collected = true)), still, 2_000L)
        assertThat(leaves[0].checkScale(2_000L)).isWithin(TINY).of(0f)
        assertThat(leaves[0].checkScale(2_160L)).isGreaterThan(1f)
        assertThat(leaves[0].checkScale(2_240L)).isEqualTo(1f)
        leaves.update(listOf(leaf(1, 0.2f).copy(collected = true)), still, 3_000L)
        assertThat(leaves[0].checkScale(3_000L)).isEqualTo(1f)
    }

    private companion object {
        const val TINY = 1e-4f
    }
}
