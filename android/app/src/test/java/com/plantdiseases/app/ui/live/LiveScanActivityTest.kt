package com.plantdiseases.app.ui.live

import android.content.Context
import android.content.pm.PackageManager
import android.os.Looper
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import androidx.core.view.isVisible
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.databinding.ActivityLiveScanBinding
import com.plantdiseases.app.databinding.FragmentCameraBinding
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog

/** The screen without a camera, which is as far as it gets on the JVM. Boots the real Hilt graph. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class LiveScanActivityTest {
    private fun launch(plantId: Long? = null): ActivityController<LiveScanActivity> {
        val intent = LiveScanActivity.intent(ApplicationProvider.getApplicationContext<Context>(), plantId)
        return Robolectric.buildActivity(LiveScanActivity::class.java, intent).setup()
    }

    private fun LiveScanActivity.page() =
        ActivityLiveScanBinding.bind(findViewById<ViewGroup>(android.R.id.content).getChildAt(0))

    private fun LiveScanActivity.answerPermission(result: Int) {
        val asked = shadowOf(this).lastRequestedPermission
        onRequestPermissionsResult(asked.requestCode, asked.requestedPermissions, intArrayOf(result))
    }

    @Test
    fun withoutPermissionTheScreenAsksOnceAndKeepsAButton() {
        val controller = launch()
        val activity = controller.get()
        val page = activity.page()
        assertThat(shadowOf(activity).lastRequestedPermission.requestedPermissions.toList())
            .containsExactly(android.Manifest.permission.CAMERA)
        assertThat(page.liveHint.text.toString()).isEqualTo(activity.getString(R.string.camera_permission_needed))
        assertThat(page.liveAction.text.toString()).isEqualTo(activity.getString(R.string.grant_permission))
        assertThat(page.liveAction.isVisible).isTrue()
        assertThat(page.liveBusy.isVisible).isFalse()
        assertThat(page.root.keepScreenOn).isFalse()
        // Nothing about the scan is on the screen before there is one.
        for (view in listOf(page.liveProgress, page.liveTorch, page.liveWalk, page.liveInfo, page.liveDebug)) {
            assertThat(view.isVisible).isFalse()
        }
    }

    @Test
    fun aRefusedPermissionLeadsToTheSettings() {
        val controller = launch()
        val activity = controller.get()
        val page = activity.page()
        activity.answerPermission(PackageManager.PERMISSION_DENIED)
        assertThat(page.liveHint.text.toString()).isEqualTo(activity.getString(R.string.live_scan_camera_blocked))
        // Coming back without a change asks nothing again and keeps the way on.
        controller.pause().resume()
        assertThat(page.liveAction.text.toString()).isEqualTo(activity.getString(R.string.live_scan_open_settings))
        page.liveAction.performClick()
        assertThat(shadowOf(activity).nextStartedActivity.action).isEqualTo(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
    }

    @Test
    fun theTitleExplainsTheScanAndWhereThePhotosGo() {
        val activity = launch().get()
        assertThat(LiveIntro(activity).seen).isFalse()
        activity.page().liveTitle.performClick()
        shadowOf(Looper.getMainLooper()).idle()
        val sheet = ShadowDialog.getLatestDialog()
        assertThat(sheet.isShowing).isTrue()
        val shown = arrayListOf<View>()
        for (text in listOf(R.string.live_scan_intro, R.string.live_scan_local)) {
            checkNotNull(sheet.window).decorView.findViewsWithText(shown, activity.getString(text), View.FIND_VIEWS_WITH_TEXT)
        }
        assertThat(shown).hasSize(2)
        sheet.findViewById<View>(R.id.live_intro_start).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        assertThat(sheet.isShowing).isFalse()
        assertThat(LiveIntro(activity).seen).isTrue()
    }

    @Test
    fun theEntryOnTheCameraScreenIsLabelledAndHiddenUntilTheServerOpensIt() {
        val activity = launch().get()
        val entry = FragmentCameraBinding.inflate(activity.layoutInflater).btnLiveScan
        assertThat(entry.text.toString()).isEqualTo(activity.getString(R.string.live_scan_open))
        assertThat(entry.isVisible).isFalse()
    }

    @Test
    fun theCloseButtonAlwaysWorksAndThePlantIsHandedOn() {
        val activity = launch(plantId = 7L).get()
        assertThat(activity.intent.getLongExtra(LiveScanActivity.EXTRA_PLANT_ID, 0L)).isEqualTo(7L)
        activity.page().liveClose.performClick()
        assertThat(activity.isFinishing).isTrue()
        assertThat(launch().get().intent.hasExtra(LiveScanActivity.EXTRA_PLANT_ID)).isFalse()
    }
}
