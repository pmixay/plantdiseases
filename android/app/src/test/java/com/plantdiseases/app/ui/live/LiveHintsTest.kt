package com.plantdiseases.app.ui.live

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.VisibleLeaf
import org.junit.Test

class LiveHintsTest {
    private val leaf = VisibleLeaf(1, Box(0.2f, 0.2f, 0.4f, 0.4f), seenMs = 0L)

    private fun frame(hint: Hint, leaves: List<VisibleLeaf> = listOf(leaf), complete: Boolean = false) =
        LiveFrame(leaves, timestampMs = 0L, hint = hint, goal = 8, complete = complete)

    private fun ar(direction: ArDirection) = ArProgress(direction, setOf(0), 12, 0, 3)

    @Test
    fun oneLineAtATimeAndTheOneThatMattersMost() {
        assertThat(liveLine(frame(Hint.CLOSER), null, null)).isEqualTo(R.string.live_scan_closer)
        // The way around the plant is only of interest when nothing is left to collect here.
        assertThat(liveLine(frame(Hint.CLOSER), ar(ArDirection.LEFT), null)).isEqualTo(R.string.live_scan_closer)
        assertThat(liveLine(frame(Hint.CLOSER), ar(ArDirection.RANGE), null)).isEqualTo(R.string.live_scan_closer)
        assertThat(liveLine(frame(Hint.CLOSER), ar(ArDirection.TRACKING), null)).isEqualTo(R.string.live_scan_ar_tracking)
        assertThat(liveLine(frame(Hint.DONE, complete = true), ar(ArDirection.TRACKING), null)).isEqualTo(R.string.live_scan_done)
    }

    @Test
    fun arSaysWhichWayAroundThePlant() {
        val around = frame(Hint.MOVE_AROUND)
        assertThat(liveLine(around, null, null)).isEqualTo(R.string.live_scan_around)
        assertThat(liveLine(around, ar(ArDirection.LEFT), null)).isEqualTo(R.string.live_scan_around_left)
        assertThat(liveLine(around, ar(ArDirection.RIGHT), null)).isEqualTo(R.string.live_scan_around_right)
        assertThat(liveLine(around, ar(ArDirection.RANGE), null)).isEqualTo(R.string.live_scan_ar_range)
    }

    @Test
    fun aDarkPictureExplainsWhyThereAreNoLeaves() {
        val empty = frame(Hint.FIND_LEAVES, leaves = emptyList())
        assertThat(liveLine(empty, null, null)).isEqualTo(R.string.live_scan_find_leaves)
        assertThat(liveLine(empty, null, Hint.MORE_LIGHT)).isEqualTo(R.string.live_scan_dark)
        assertThat(liveLine(frame(Hint.HOLD_STILL), null, Hint.MORE_LIGHT)).isEqualTo(R.string.live_scan_still)
    }

    @Test
    fun aMissingSideAsksForAStepAside() {
        assertThat(liveLine(frame(Hint.MOVE_ASIDE), null, null)).isEqualTo(R.string.live_scan_side)
        assertThat(liveLine(frame(Hint.GO_BACK), null, null)).isEqualTo(R.string.live_scan_go_back)
    }

    @Test
    fun aLineStaysLongEnoughToBeRead() {
        val line = LineHold()
        assertThat(line.next(1, 0L)).isEqualTo(1)
        assertThat(line.next(2, 1_000L)).isEqualTo(1)
        assertThat(line.next(2, 1_200L)).isEqualTo(2)
        assertThat(line.next(3, 1_300L, urgent = true)).isEqualTo(3)
        assertThat(line.next(1, 2_400L)).isEqualTo(3)
        assertThat(line.next(1, 2_500L)).isEqualTo(1)
    }
}
