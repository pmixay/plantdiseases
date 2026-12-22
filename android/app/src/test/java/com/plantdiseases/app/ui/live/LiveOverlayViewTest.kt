package com.plantdiseases.app.ui.live

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.MotionEvent
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.BoxMotion
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.VisibleLeaf
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveOverlayViewTest {
    private val view = LiveOverlayView(ApplicationProvider.getApplicationContext())
    private val leaf = VisibleLeaf(1, Box(0.1f, 0.1f, 0.5f, 0.5f), seenMs = 0L, hint = Hint.CLOSER, primary = true)
    private val taps = mutableListOf<Int?>()
    private var motion = BoxMotion { it.box }

    private fun frame(vararg leaves: VisibleLeaf) =
        LiveFrame(leaves.toList(), timestampMs = 0L, hint = Hint.KEEP_GOING, goal = 8)

    private fun touch(action: Int, x: Float, y: Float) {
        val event = MotionEvent.obtain(0L, 1L, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    private fun tap(x: Float, y: Float) {
        touch(MotionEvent.ACTION_DOWN, x, y)
        touch(MotionEvent.ACTION_UP, x, y)
    }

    private fun draw() {
        val picture = Bitmap.createBitmap(400, 400, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(picture))
        picture.recycle()
    }

    @Before
    fun layOut() {
        view.layout(0, 0, 400, 400)
        view.setCameraSpace(10, 300)
        view.connect({ motion }, { listOf(0.7f to 0.7f) }, { id, _, _ -> taps.add(id) }, {})
    }

    @Test
    fun aTapSelectsALeafAndASecondTapReleasesIt() {
        view.start()
        view.showLive(frame(leaf))
        tap(100f, 100f)
        tap(100f, 100f)
        tap(300f, 300f)
        assertThat(taps).containsExactly(1, null, null).inOrder()
    }

    @Test
    fun aTapMeansTheLeafWhereItIsDrawnNow() {
        view.start()
        view.showLive(frame(leaf))
        motion = BoxMotion { Box(0.6f, 0.6f, 0.9f, 0.9f) }
        draw()
        tap(300f, 300f)
        tap(100f, 100f)
        assertThat(taps).containsExactly(1, null).inOrder()
    }

    @Test
    fun onlyATapInsideARunningPassCounts() {
        view.showLive(frame(leaf))
        tap(100f, 100f)
        touch(MotionEvent.ACTION_DOWN, 100f, 100f)
        view.start()
        view.showLive(frame(leaf))
        touch(MotionEvent.ACTION_UP, 100f, 100f)
        touch(MotionEvent.ACTION_DOWN, 100f, 100f)
        touch(MotionEvent.ACTION_MOVE, 160f, 100f)
        touch(MotionEvent.ACTION_UP, 160f, 100f)
        view.freeze()
        tap(100f, 100f)
        assertThat(taps).isEmpty()
    }

    @Test
    fun drawsEveryStateOfAPass() {
        draw()
        view.start()
        draw()
        view.showLive(frame(leaf, leaf.copy(id = 2, collected = true, hint = null, primary = false)))
        tap(100f, 100f)
        draw()
        for (direction in listOf(ArDirection.AIM, ArDirection.LEFT, ArDirection.TRACKING)) {
            val current = if (direction == ArDirection.LEFT) 11 else null
            view.showDirections(ArProgress(direction, setOf(0, 11), 12, current, 5))
            draw()
        }
        view.showLive(frame())
        draw()
        view.freeze()
        draw()
        view.clear()
        draw()
    }
}
