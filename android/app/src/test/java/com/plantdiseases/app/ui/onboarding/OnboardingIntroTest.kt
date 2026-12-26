package com.plantdiseases.app.ui.onboarding

import android.app.Application
import android.content.Context
import android.view.LayoutInflater
import android.view.View
import android.widget.TextView
import androidx.appcompat.view.ContextThemeWrapper
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.util.PrivacyConsentPrefs
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class OnboardingIntroTest {
    private val app: Context = ApplicationProvider.getApplicationContext()
    private val prefs = app.getSharedPreferences(OnboardingActivity.PREFS_NAME, Context.MODE_PRIVATE)
    private val context = ContextThemeWrapper(app, R.style.Theme_PlantDiseases)

    @Test
    fun onlyNewInstallsThatHaveNotSeenIntroGetIt() {
        assertThat(OnboardingActivity.shouldShowIntro(app)).isTrue()

        prefs.edit().putBoolean(OnboardingActivity.KEY_INTRO_SEEN, true).apply()
        assertThat(OnboardingActivity.shouldShowIntro(app)).isFalse()

        prefs.edit().remove(OnboardingActivity.KEY_INTRO_SEEN)
            .putBoolean(OnboardingActivity.KEY_ONBOARDING_DONE, true).apply()
        assertThat(OnboardingActivity.shouldShowIntro(app)).isFalse()
    }

    @Test
    fun skipOnlyMarksIntroSeen() {
        var continued = false
        val intro = OnboardingIntro(
            LayoutInflater.from(context),
            initialPosition = 0,
            onSeen = { prefs.edit().putBoolean(OnboardingActivity.KEY_INTRO_SEEN, true).apply() },
            onContinue = { continued = true },
        )

        assertThat(intro.root.findViewById<View>(R.id.intro_skip).performClick()).isTrue()
        assertThat(continued).isTrue()
        assertThat(OnboardingActivity.shouldShowIntro(app)).isFalse()
        assertThat(OnboardingActivity.isOnboardingDone(app)).isFalse()
        assertThat(PrivacyConsentPrefs(app).trainingEnabled).isFalse()
    }

    @Test
    fun buttonsAdvanceOnePageAndOnlyFinishMarksSeen() {
        var seen = 0
        var exits = 0
        val intro = OnboardingIntro(LayoutInflater.from(context), 0, { seen++ }, { exits++ })
        intro.play()
        for (page in TourPage.entries) {
            assertThat(intro.page).isEqualTo(page)
            assertThat(seen).isEqualTo(0)
            assertThat(exits).isEqualTo(0)
            intro.click(R.id.intro_continue)
        }
        assertThat(seen).isEqualTo(1)
        assertThat(exits).isEqualTo(1)
        assertThat(OnboardingActivity.isOnboardingDone(app)).isFalse()
        assertThat(PrivacyConsentPrefs(app).trainingEnabled).isFalse()
        intro.release()
    }

    @Test
    fun shutterAndQuestionAreInteractiveAndRestoreWithoutSendingAnything() {
        val intro = OnboardingIntro(LayoutInflater.from(context), 0, { error("seen") }, { error("exit") })
        intro.click(R.id.intro_continue)
        intro.click(R.id.btn_capture)
        assertThat(intro.page).isEqualTo(TourPage.RESULT)
        intro.click(R.id.intro_continue)
        intro.click(R.id.tour_second)
        intro.click(R.id.intro_continue)
        val restored = OnboardingIntro(LayoutInflater.from(context), intro.position, {}, {})
        assertThat(restored.page).isEqualTo(TourPage.ADVICE)
        assertThat(restored.back()).isTrue()
        assertThat(restored.root.findViewById<View>(R.id.tour_second).isSelected).isTrue()
        intro.release()
        restored.release()
    }

    @Test
    fun roomTopicRepliesAndRestartWorkLocally() {
        val intro = OnboardingIntro(LayoutInflater.from(context), 0, { error("seen") }, { error("exit") })
        repeat(5) { intro.click(R.id.intro_continue) }
        intro.click(R.id.tour_second)
        intro.click(R.id.intro_continue)
        assertThat(intro.text(R.id.room_name)).isEqualTo(context.getString(R.string.tour_study))
        intro.click(R.id.room_card)
        assertThat(intro.text(R.id.plant_subtitle)).isEqualTo(context.getString(R.string.tour_today))
        intro.click(R.id.plant_card)
        intro.click(R.id.intro_continue)
        assertThat(intro.text(R.id.et_body)).isEqualTo(context.getString(R.string.tour_post1))
        intro.root.findViewById<View>(R.id.chip_tip).performClick()
        assertThat(intro.text(R.id.et_body)).isEqualTo(context.getString(R.string.tour_tip_body))
        intro.root.findViewById<View>(R.id.chip_question).performClick()
        intro.click(R.id.btn_add_photo)
        assertThat(intro.root.findViewById<View>(R.id.tour_extra).visibility).isEqualTo(View.VISIBLE)
        intro.click(R.id.tour_extra)
        intro.release()
        val pests = OnboardingIntro(LayoutInflater.from(context), intro.position or (4L shl 4), {}, {})
        assertThat(pests.text(R.id.et_body)).isEqualTo(context.getString(R.string.tour_post2))
        pests.click(R.id.intro_continue)
        assertThat(pests.text(R.id.tv_body)).isEqualTo(context.getString(R.string.tour_response2))
        pests.click(R.id.tour_more)
        assertThat(pests.text(R.id.tv_body)).isEqualTo(context.getString(R.string.tour_other2))
        pests.click(R.id.intro_skip)
        assertThat(pests.position).isEqualTo(0)
        assertThat(pests.back()).isFalse()
        pests.release()
    }

    @Test
    fun cameraUsesLocalControlsAndKeepsChosenPhoto() {
        val camera = OnboardingIntro(LayoutInflater.from(context), TourPage.CAMERA.ordinal.toLong(), {}, {})
        assertThat(camera.root.findViewById<View>(R.id.intro_continue).visibility).isEqualTo(View.INVISIBLE)
        camera.click(R.id.btn_flash)
        assertThat(camera.root.findViewById<View>(R.id.btn_flash).isSelected).isTrue()
        camera.click(R.id.btn_gallery)
        val restored = OnboardingIntro(LayoutInflater.from(context), camera.position, {}, {})
        restored.click(R.id.btn_capture)
        assertThat(restored.page).isEqualTo(TourPage.RESULT)
        assertThat(restored.position shr 4).isEqualTo(128L)
        camera.release()
        restored.release()
    }

    @Test
    fun mutedTourStaysMutedAfterRecreation() {
        val first = OnboardingIntro(LayoutInflater.from(context), 0, {}, {})
        first.click(R.id.intro_audio)
        first.click(R.id.intro_continue)
        val restored = OnboardingIntro(LayoutInflater.from(context), first.position, {}, {})
        val button = restored.root.findViewById<View>(R.id.intro_audio)
        assertThat(button.contentDescription).isEqualTo(context.getString(R.string.tour_sound_on))
        assertThat(restored.page).isEqualTo(TourPage.CAMERA)
        restored.click(R.id.intro_audio)
        assertThat(restored.position).isEqualTo(1L)
        first.release()
        restored.release()
    }

    private fun OnboardingIntro.click(id: Int) {
        val control = if (id == R.id.intro_continue && page == TourPage.CAMERA) R.id.btn_capture else id
        assertThat(root.findViewById<View>(control).performClick()).isTrue()
    }

    private fun OnboardingIntro.text(id: Int) = root.findViewById<TextView>(id).text.toString()
}
