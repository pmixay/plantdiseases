package com.plantdiseases.app.ui.garden

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Covers the rotating hint helpers of [DoctorChatSheet]. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class DoctorChatSheetHintsTest {

    private val context: Context get() = ApplicationProvider.getApplicationContext()

    @Test
    fun nextHintIndexWrapsAround() {
        assertThat(DoctorChatSheet.nextHintIndex(0, 4)).isEqualTo(1)
        assertThat(DoctorChatSheet.nextHintIndex(3, 4)).isEqualTo(0)
    }

    @Test
    fun nextHintIndexIsSafeForEmptyList() {
        assertThat(DoctorChatSheet.nextHintIndex(0, 0)).isEqualTo(0)
    }

    @Test
    fun hintLinesAreNonBlankAndDistinct() {
        val lines = DoctorChatSheet.hintLines(context)
        assertThat(lines).hasSize(4)
        assertThat(lines.all { it.isNotBlank() }).isTrue()
        assertThat(lines.toSet()).hasSize(lines.size)
    }
}
