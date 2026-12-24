package com.plantdiseases.app.ui.live

import android.app.Dialog
import android.content.Context
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.plantdiseases.app.R
import com.plantdiseases.app.ui.legal.PrivacyPolicyActivity

private const val PREFS_NAME = "plantdiseases_prefs"
private const val KEY_AR_NOTICE = "live_ar_notice_accepted"

/**
 * Asks before the scan starts over in the other mode, or runs [start] at once when there is nothing
 * to ask. Google requires an app to say that it uses ARCore, so that comes before the first AR scan.
 */
internal fun askForMode(context: Context, ar: Boolean, losesLeaves: Boolean, start: () -> Unit): Dialog? {
    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val notice = ar && !prefs.getBoolean(KEY_AR_NOTICE, false)
    if (!notice && !losesLeaves) {
        start()
        return null
    }
    val body = listOfNotNull(
        R.string.live_scan_start_over_body.takeIf { losesLeaves },
        R.string.live_scan_ar_notice.takeIf { notice },
    )
    val question = MaterialAlertDialogBuilder(context)
        .setTitle(if (losesLeaves) R.string.live_scan_start_over_title else R.string.live_scan_ar_notice_title)
        .setMessage(body.joinToString("\n\n") { context.getString(it) })
        .setPositiveButton(if (notice) R.string.live_scan_use_ar else R.string.live_scan_again) { _, _ ->
            if (notice) prefs.edit().putBoolean(KEY_AR_NOTICE, true).apply()
            start()
        }
        .setNegativeButton(R.string.cancel, null)
    if (notice) {
        question.setNeutralButton(R.string.privacy_policy_title) { _, _ ->
            context.startActivity(PrivacyPolicyActivity.intent(context))
        }
    }
    return question.show()
}
