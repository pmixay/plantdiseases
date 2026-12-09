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
    fun continueWorksBeforePlaybackAndOnlyMarksIntroSeen() {
        var continued = false
        val intro = OnboardingIntro(
            LayoutInflater.from(context),
            initialPosition = 0,
            onSeen = { prefs.edit().putBoolean(OnboardingActivity.KEY_INTRO_SEEN, true).apply() },
            onContinue = { continued = true },
        )

        assertThat(intro.root.findViewById<View>(R.id.intro_continue).performClick()).isTrue()
        assertThat(continued).isTrue()
        assertThat(OnboardingActivity.shouldShowIntro(app)).isFalse()
        assertThat(OnboardingActivity.isOnboardingDone(app)).isFalse()
        assertThat(PrivacyConsentPrefs(app).trainingEnabled).isFalse()
    }

    @Test
    fun restoredPositionImmediatelyDisplaysTheMatchingScene() {
        val intro = OnboardingIntro(LayoutInflater.from(context), OnboardingIntro.FINDING_MS + 180, {}, {})

        assertThat(intro.root.findViewById<TextView>(R.id.intro_scene_body).text.toString())
            .isEqualTo(context.getString(R.string.intro_finding_body))
        assertThat(intro.position).isEqualTo(OnboardingIntro.FINDING_MS + 180)
    }
}
