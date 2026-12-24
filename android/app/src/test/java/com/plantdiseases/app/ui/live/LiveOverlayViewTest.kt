package com.plantdiseases.app.ui.live

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.view.MotionEvent
import android.view.View
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.ScanType
import com.plantdiseases.app.util.live.VisibleLeaf
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveOverlayViewTest {
    private fun leaf(id: Int, side: Float = 0.1f, state: LeafState = LeafState.SEEN, skipped: Boolean = false) =
        VisibleLeaf(id, Box(0f, 0f, side, side), state, skipped = skipped)

    @Test
    fun atMostEightLeavesHaveAnOutlineAndTheTappedAndDoubtfulOnesComeFirst() {
        val leaves = (1..20).map { leaf(it, side = it / 100f) } +
            leaf(21, side = 0.01f, state = LeafState.UNSURE) +
            leaf(22, side = 0.01f, skipped = true).copy(locked = true)
        assertThat(outlined(leaves, emptySet()).map { it.id })
            .containsExactly(22, 21, 20, 19, 18, 17, 16, 15).inOrder()
    }

    @Test
    fun anOutlineIsNotHandedOverWhenAnotherLeafIsALittleLarger() {
        val leaves = (1..9).map { leaf(it, side = it / 10f) }
        assertThat(outlined(leaves, setOf(1)).map { it.id }).contains(1)
        assertThat(outlined(leaves, emptySet()).map { it.id }).doesNotContain(1)
    }

    @Test
    fun aLeafTheScanDoesNotWaitForHasNoOutline() {
        assertThat(outlined(listOf(leaf(1, skipped = true), leaf(2)), setOf(1)).map { it.id }).containsExactly(2)
    }

    @Test
    fun theColourDoesNotTellHowHealthyALeafIs() {
        val settled = LeafState.entries.map { outlineColor(leaf(1, state = it).copy(settled = true)) }
        assertThat(settled.toSet()).containsExactly(Color.WHITE)
        val closer = outlineColor(leaf(1, state = LeafState.UNSURE))
        assertThat(closer).isNotEqualTo(Color.WHITE)
        assertThat(outlineColor(leaf(1, state = LeafState.DISEASED))).isEqualTo(closer)
        assertThat(outlineColor(leaf(1, state = LeafState.UNSURE).copy(locked = true))).isNotEqualTo(closer)
    }

    @Test
    fun anOutlineGlidesToItsNewPlaceUnlessMotionIsReduced() {
        val near = VisibleLeaf(1, Box(0f, 0f, 0.25f, 0.25f), LeafState.SEEN)
        val far = near.copy(box = Box(0.5f, 0f, 0.75f, 0.25f))
        val ease = OutlineEase()
        ease.move(0, listOf(near), animate = true)
        assertThat(ease.at(0, 1)).isEqualTo(near.box)
        ease.move(1_000, listOf(far, near.copy(id = 2)), animate = true)
        assertThat(ease.at(1_000, 1)).isEqualTo(near.box)
        assertThat(ease.at(1_000, 2)).isEqualTo(near.box)
        val between = checkNotNull(ease.at(1_060, 1)).left
        assertThat(between).isGreaterThan(0f)
        assertThat(between).isLessThan(0.5f)
        assertThat(ease.moving(1_060)).isTrue()
        assertThat(ease.at(1_000 + OutlineEase.EASE_MS, 1)).isEqualTo(far.box)
        assertThat(ease.moving(1_000 + OutlineEase.EASE_MS)).isFalse()

        ease.move(2_000, listOf(near), animate = false)
        assertThat(ease.at(2_000, 1)).isEqualTo(near.box)
        assertThat(ease.moving(2_000)).isFalse()
        assertThat(ease.at(2_000, 2)).isNull()
    }

    @Test
    fun tapUsesFullDetectionListAndTheSameFittedRectangleAsArDrawing() {
        val view = LiveOverlayView(ApplicationProvider.getApplicationContext())
        view.layout(0, 0, 400, 400)
        val wide = Bitmap.createBitmap(400, 200, Bitmap.Config.ARGB_8888)
        val large = VisibleLeaf(1, Box(0f, 0f, 1f, 1f), LeafState.SCANNING)
        val small = large.copy(id = 2, box = Box(0.2f, 0f, 0.4f, 0.2f))
        val frame = LiveFrame(listOf(large, small), Hint.KEEP_GOING, 12, 0, scanType = ScanType.SAMPLE)
        view.showLive(frame)
        assertThat(view.toggleTarget(100f, 40f)).isEqualTo(2)
        assertThat(view.toggleTarget(100f, 40f)).isNull()
        view.showLive(frame, wide)
        assertThat(view.toggleTarget(100f, 120f)).isEqualTo(2)
        assertThat(view.toggleTarget(100f, 40f)).isNull()
        assertThat(view.toggleTarget(200f, 200f)).isEqualTo(1)
        view.show(emptyList())
        assertThat(view.toggleTarget(200f, 200f)).isNull()
        wide.recycle()
    }

    @Test
    fun aTapCannotSpanPassesOrEndOutsideTheCameraSpace() {
        val view = LiveOverlayView(ApplicationProvider.getApplicationContext())
        view.layout(0, 0, 400, 400)
        view.setCameraSpace(10, 300)
        val leaf = VisibleLeaf(1, Box(0f, 0f, 1f, 1f), LeafState.SCANNING)
        val frame = LiveFrame(listOf(leaf), Hint.KEEP_GOING, 1, 0)
        var running = false
        val taps = mutableListOf<Int?>()
        view.onCameraTouch({ running }, {}) { id, _, _ -> taps.add(id) }
        fun touch(action: Int, y: Float = 100f) {
            val event = MotionEvent.obtain(0L, 1L, action, 100f, y, 0)
            view.dispatchTouchEvent(event)
            event.recycle()
        }
        touch(MotionEvent.ACTION_DOWN)
        running = true
        view.showLive(frame)
        touch(MotionEvent.ACTION_UP)
        touch(MotionEvent.ACTION_DOWN)
        view.show(emptyList())
        view.showLive(frame)
        touch(MotionEvent.ACTION_UP)
        touch(MotionEvent.ACTION_DOWN, 299f)
        touch(MotionEvent.ACTION_UP, 300f)
        touch(MotionEvent.ACTION_DOWN)
        touch(MotionEvent.ACTION_UP)
        assertThat(taps).containsExactly(1)
    }

    @Test
    fun replacingAFrameRecyclesItAfterTheNextDraw() {
        val view = LiveOverlayView(ApplicationProvider.getApplicationContext())
        view.measure(
            View.MeasureSpec.makeMeasureSpec(320, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(240, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, 320, 240)
        val first = Bitmap.createBitmap(32, 24, Bitmap.Config.ARGB_8888)
        val second = Bitmap.createBitmap(32, 24, Bitmap.Config.ARGB_8888)
        val firstCanvas = Bitmap.createBitmap(320, 240, Bitmap.Config.ARGB_8888)
        val secondCanvas = Bitmap.createBitmap(320, 240, Bitmap.Config.ARGB_8888)
        try {
            val leaf = VisibleLeaf(1, Box(0.1f, 0.1f, 0.4f, 0.4f), LeafState.SEEN, checking = true)
            val progress = ArProgress(ArDirection.LEFT, setOf(0), 24, 0, 1)
            view.setCameraSpace(10, 210)
            view.showLive(LiveFrame(listOf(leaf), Hint.KEEP_GOING, 1, 0), first, progress)
            view.draw(Canvas(firstCanvas))
            view.show(emptyList(), second)
            assertThat(first.isRecycled).isFalse()
            view.draw(Canvas(secondCanvas))
            assertThat(first.isRecycled).isTrue()
            assertThat(second.isRecycled).isFalse()
        } finally {
            if (!second.isRecycled) second.recycle()
            if (!firstCanvas.isRecycled) firstCanvas.recycle()
            if (!secondCanvas.isRecycled) secondCanvas.recycle()
        }
    }
}
