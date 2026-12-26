package com.plantdiseases.app.ui.live

import android.app.Application
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.ContextThemeWrapper
import android.view.LayoutInflater
import android.view.View.MeasureSpec
import androidx.core.view.isVisible
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.databinding.ActivityLiveScanBinding
import com.plantdiseases.app.util.live.CollectedLeaf
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The scan screen on a small phone, with normal and with the largest text. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScanLayoutTest {
    private fun screen(textSize: Float = 1f): ActivityLiveScanBinding {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val settings = Configuration(app.resources.configuration).apply { fontScale = textSize }
        val context = ContextThemeWrapper(app.createConfigurationContext(settings), R.style.Theme_PlantDiseases)
        val binding = ActivityLiveScanBinding.inflate(LayoutInflater.from(context))
        binding.liveCheck.isVisible = true
        binding.liveCheck.text = context.resources.getQuantityString(R.plurals.live_scan_check, 5, 5)
        binding.liveHint.setText(R.string.live_scan_ar_range)
        val density = context.resources.displayMetrics.density
        val wide = (320 * density).toInt()
        val high = (533 * density).toInt()
        binding.root.measure(
            MeasureSpec.makeMeasureSpec(wide, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(high, MeasureSpec.EXACTLY),
        )
        binding.root.layout(0, 0, wide, high)
        return binding
    }

    private fun check(binding: ActivityLiveScanBinding) {
        val density = binding.root.resources.displayMetrics.density
        assertThat(binding.livePanel.top).isGreaterThan((binding.root.height * 0.4f).toInt())
        assertThat(binding.livePanel.bottom).isAtMost(binding.root.height)
        assertThat(binding.liveCheck.bottom).isAtMost(binding.livePanel.height)
        assertThat(binding.liveCheck.height).isAtLeast((48 * density).toInt())
        assertThat(binding.liveTop.bottom).isLessThan(binding.livePanel.top)
    }

    @Test
    fun theButtonIsOnScreenAndTheUpperPartOfThePictureStaysFree() {
        check(screen())
        check(screen(textSize = 2f))
    }

    @Test
    fun placesCountTheCollectedLeavesForTalkBack() {
        val binding = screen()
        val slots = binding.liveSlots
        assertThat(slots.contentDescription).isNull()
        val photo = Bitmap.createBitmap(120, 80, Bitmap.Config.ARGB_8888)
        slots.show(5, listOf(CollectedLeaf(1, photo, false), CollectedLeaf(4, null, true)))
        assertThat(slots.contentDescription.toString()).isEqualTo("2 of 5 leaves collected")
        slots.draw(Canvas(Bitmap.createBitmap(slots.width, slots.height, Bitmap.Config.ARGB_8888)))
        slots.show(0, emptyList())
        assertThat(slots.contentDescription).isNull()
    }
}
