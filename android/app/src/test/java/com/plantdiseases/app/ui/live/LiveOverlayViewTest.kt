package com.plantdiseases.app.ui.live

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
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
    @Test
    fun denseOverlayCapsOutlinesAndKeepsCheckingAndFlaggedLeaves() {
        val box = Box(0f, 0f, 0.1f, 0.1f)
        val leaves = (1..20).map { id ->
            VisibleLeaf(id, box, if (id == 15) LeafState.UNSURE else LeafState.SCANNING, sampled = id <= 4)
        }
        val visible = sampleOutlines(leaves)
        assertThat(visible).hasSize(5)
        assertThat(visible.map { it.id }).contains(15)
        assertThat(visible.map { it.id }).containsExactly(15, 1, 2, 3, 4).inOrder()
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
        view.onCameraTap({ running }) { id, _, _ -> taps.add(id) }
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
