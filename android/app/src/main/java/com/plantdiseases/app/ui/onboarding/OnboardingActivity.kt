package com.plantdiseases.app.ui.onboarding

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Bundle
import android.view.View
import androidx.activity.addCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding
import com.plantdiseases.app.MainActivity
import com.plantdiseases.app.databinding.ActivityOnboardingBinding
import com.plantdiseases.app.ui.account.AccountActivity
import com.plantdiseases.app.ui.legal.PrivacyPolicyActivity
import com.plantdiseases.app.ui.onboarding.guidance.OnboardingStateStore
import com.plantdiseases.app.util.LocaleHelper
import com.plantdiseases.app.util.PrivacyConsentPrefs
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject

/**
 * First-launch preview followed by the photo use disclosure and a pinned consent button.
 *
 * The user cannot start without accepting model improvement (de-identified
 * images feed the training store); there is no switch for it, and the line
 * above the button says so. Error reports are offered afterwards in a pop-up
 * on the main screen (default on).
 */
@AndroidEntryPoint
class OnboardingActivity : AppCompatActivity() {

    private var intro: OnboardingIntro? = null

    @Inject
    lateinit var onboardingState: OnboardingStateStore

    @Inject
    lateinit var privacyConsentPrefs: PrivacyConsentPrefs

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val position = savedInstanceState?.getLong(KEY_INTRO_POSITION) ?: 0L
        if (savedInstanceState?.containsKey(KEY_INTRO_POSITION) == true || shouldShowIntro(this)) {
            val preview = OnboardingIntro(layoutInflater, position, ::markIntroSeen, ::showDisclosure)
            intro = preview
            onBackPressedDispatcher.addCallback(this) {
                if (intro?.back() != true) {
                    isEnabled = false
                    onBackPressedDispatcher.onBackPressed()
                }
            }
            setContentView(preview.root)
            applyEdgeToEdge(preview.root)
        } else {
            showDisclosure()
        }
    }

    override fun onResume() {
        super.onResume()
        intro?.play()
    }

    override fun onPause() {
        intro?.pause()
        super.onPause()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        intro?.let { outState.putLong(KEY_INTRO_POSITION, it.position) }
    }

    override fun onDestroy() {
        intro?.release()
        super.onDestroy()
    }

    private fun markIntroSeen() {
        getSharedPreferences(PREFS_NAME, MODE_PRIVATE).edit().putBoolean(KEY_INTRO_SEEN, true).apply()
    }

    private fun showDisclosure() {
        intro?.release()
        intro = null
        val binding = ActivityOnboardingBinding.inflate(layoutInflater)
        setContentView(binding.root)
        applyEdgeToEdge(binding.root)

        binding.consentPrivacyLink.setOnClickListener {
            startActivity(PrivacyPolicyActivity.intent(this))
        }
        binding.btnStart.setOnClickListener { finishOnboarding() }
    }

    /** Draws behind the transparent system bars, pads the content clear of
     *  them and keeps the bar icons legible on the page background, which
     *  follows the app theme on both pages (light, or dark at night). */
    private fun applyEdgeToEdge(root: View) {
        val nightMode = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        val darkBackground = nightMode == Configuration.UI_MODE_NIGHT_YES
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, root).apply {
            isAppearanceLightStatusBars = !darkBackground
            isAppearanceLightNavigationBars = !darkBackground
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            v.updatePadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        ViewCompat.requestApplyInsets(root)
    }

    private fun finishOnboarding() {
        privacyConsentPrefs.setTrainingEnabled(true)
        val wasOnboarded = isOnboardingDone(this)
        getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ONBOARDING_DONE, true)
            .apply()
        // This explicit call is what distinguishes a genuinely new install
        // from an upgrade whose versioned guidance store does not exist yet.
        // An already-onboarded install only re-accepts the new terms.
        if (!wasOnboarded) onboardingState.startForNewInstall()
        val next = if (!wasOnboarded) {
            AccountActivity.onboardingIntent(this)
        } else {
            Intent(this, MainActivity::class.java)
        }
        startActivity(next)
        finish()
    }

    companion object {
        const val PREFS_NAME = "plantdiseases_prefs"
        const val KEY_ONBOARDING_DONE = "onboarding_done"
        internal const val KEY_INTRO_SEEN = "onboarding_intro_seen"
        private const val KEY_INTRO_POSITION = "onboarding_intro_position"

        fun isOnboardingDone(context: Context): Boolean = context.getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
            .getBoolean(KEY_ONBOARDING_DONE, false)

        internal fun shouldShowIntro(context: Context): Boolean =
            !isOnboardingDone(context) &&
                !context.getSharedPreferences(PREFS_NAME, MODE_PRIVATE).getBoolean(KEY_INTRO_SEEN, false)
    }
}
