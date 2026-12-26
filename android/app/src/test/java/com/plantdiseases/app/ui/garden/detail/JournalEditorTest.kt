package com.plantdiseases.app.ui.garden.detail

import android.app.Application
import android.view.View
import android.widget.EditText
import androidx.appcompat.app.AppCompatActivity
import com.google.android.material.textfield.TextInputLayout
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class JournalEditorTest {
    private val activity = Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()

    @Test
    fun emptyNoteStaysOpenAndMultilineEditSavesOnce() {
        val saved = mutableListOf<String>()
        showJournalEditor(activity, R.string.add_note, R.string.note_hint, initial = "First") { saved.add(it) }
        val dialog = ShadowDialog.getLatestDialog()
        val input = dialog.findViewById<EditText>(R.id.et_dialog_input)
        assertThat(input.text.toString()).isEqualTo("First")
        input.setText("   ")
        val save = dialog.findViewById<View>(R.id.save_entry)
        save.performClick()
        assertThat(dialog.isShowing).isTrue()
        assertThat(dialog.findViewById<TextInputLayout>(R.id.til_dialog_input).error).isNotNull()
        input.setText("  First\nSecond ")
        save.performClick()
        assertThat(saved).containsExactly("First\nSecond")
        assertThat(dialog.isShowing).isFalse()
    }

    @Test
    fun wateringCanBeLoggedWithoutAComment() {
        var saved: String? = null
        showJournalEditor(activity, R.string.log_watering, R.string.watering_hint, allowEmpty = true) { saved = it }
        ShadowDialog.getLatestDialog().findViewById<View>(R.id.save_entry).performClick()
        assertThat(saved).isEqualTo("")
    }
}
