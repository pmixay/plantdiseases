package com.plantdiseases.app.ui.garden.detail

import android.text.InputFilter
import android.text.InputType
import android.view.View
import android.widget.ImageView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.google.android.material.bottomsheet.BottomSheetDialog
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import com.plantdiseases.app.R

private const val TEXT_FIELD_MAX_LENGTH = 1024

internal fun showJournalEditor(
    activity: AppCompatActivity,
    titleRes: Int,
    hintRes: Int,
    iconRes: Int = R.drawable.ic_garden,
    allowEmpty: Boolean = false,
    initial: String = "",
    onSave: (String) -> Unit,
) {
    val view = activity.layoutInflater.inflate(R.layout.dialog_gradient_input, null)
    view.findViewById<ImageView>(R.id.iv_dialog_icon).setImageResource(iconRes)
    view.findViewById<TextView>(R.id.tv_dialog_title).setText(titleRes)
    val inputLayout = view.findViewById<TextInputLayout>(R.id.til_dialog_input).apply {
        isHintEnabled = false
    }
    val input = view.findViewById<TextInputEditText>(R.id.et_dialog_input).apply {
        hint = activity.getString(hintRes)
        filters = arrayOf(InputFilter.LengthFilter(TEXT_FIELD_MAX_LENGTH))
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        minLines = 3
        maxLines = 6
        setText(initial)
        setSelection(length())
    }
    val dialog = BottomSheetDialog(activity)
    dialog.setContentView(view)
    view.findViewById<View>(R.id.cancel_entry).setOnClickListener { dialog.dismiss() }
    view.findViewById<View>(R.id.save_entry).setOnClickListener {
        val text = input.text?.toString()?.trim().orEmpty()
        if (!allowEmpty && text.isEmpty()) {
            inputLayout.error = activity.getString(R.string.journal_text_required)
            return@setOnClickListener
        }
        onSave(text)
        dialog.dismiss()
    }
    dialog.setOnShowListener {
        dialog.behavior.state = com.google.android.material.bottomsheet.BottomSheetBehavior.STATE_EXPANDED
        input.requestFocus()
        input.post {
            dialog.window?.let { WindowCompat.getInsetsController(it, input).show(WindowInsetsCompat.Type.ime()) }
        }
    }
    dialog.show()
}
