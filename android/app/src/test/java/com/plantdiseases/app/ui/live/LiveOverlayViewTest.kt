package com.plantdiseases.app.ui.live

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveOverlayViewTest {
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
            view.show(emptyList(), first)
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
