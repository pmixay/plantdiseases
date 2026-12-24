package com.plantdiseases.app.ui.live

import android.app.Application
import android.content.DialogInterface
import android.os.Looper
import android.widget.TextView
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.ui.legal.PrivacyPolicyActivity
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class ModeQuestionTest {
    private val activity = Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()
    private var starts = 0

    private fun ask(ar: Boolean, losesLeaves: Boolean = false) =
        askForMode(activity, ar, losesLeaves) { starts++ } as AlertDialog?

    private fun AlertDialog.body() = requireNotNull(findViewById<TextView>(android.R.id.message)).text.toString()

    private fun AlertDialog.press(button: Int) {
        getButton(button).performClick()
        shadowOf(Looper.getMainLooper()).idle()
    }

    @Test
    fun theFirstArScanSaysThatItRunsOnGooglesService() {
        val first = requireNotNull(ask(ar = true))
        assertThat(starts).isEqualTo(0)
        assertThat(first.body()).contains("Google Play Services for AR (ARCore)")
        assertThat(first.body()).contains("Google Privacy Policy")
        assertThat(first.body()).doesNotContain(activity.getString(R.string.live_scan_start_over_body))

        // Reading the policy or giving up is not an agreement, so it is asked again.
        first.press(DialogInterface.BUTTON_NEUTRAL)
        assertThat(shadowOf(activity).nextStartedActivity.component?.className)
            .isEqualTo(PrivacyPolicyActivity::class.java.name)
        requireNotNull(ask(ar = true)).press(DialogInterface.BUTTON_NEGATIVE)
        assertThat(starts).isEqualTo(0)

        requireNotNull(ask(ar = true)).press(DialogInterface.BUTTON_POSITIVE)
        assertThat(starts).isEqualTo(1)
        assertThat(ask(ar = true)).isNull()
        assertThat(starts).isEqualTo(2)
    }

    @Test
    fun collectedLeavesAreNotDroppedWithoutAQuestionAndThe2dScanNeedsNoNotice() {
        assertThat(ask(ar = false)).isNull()
        assertThat(starts).isEqualTo(1)

        val body = activity.getString(R.string.live_scan_start_over_body)
        assertThat(requireNotNull(ask(ar = false, losesLeaves = true)).body()).isEqualTo(body)
        val both = requireNotNull(ask(ar = true, losesLeaves = true))
        assertThat(both.body()).isEqualTo(body + "\n\n" + activity.getString(R.string.live_scan_ar_notice))
        both.press(DialogInterface.BUTTON_POSITIVE)
        assertThat(starts).isEqualTo(2)
        assertThat(requireNotNull(ask(ar = true, losesLeaves = true)).body()).isEqualTo(body)
    }
}
