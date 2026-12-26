package com.plantdiseases.app.ui.onboarding

import android.content.res.Configuration
import android.os.Bundle
import androidx.activity.addCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding

/** A separate launcher only in the isolated review APK. No consent or app state is written. */
class TourReviewActivity : AppCompatActivity() {
    private lateinit var intro: OnboardingIntro

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        intro = OnboardingIntro(layoutInflater, savedInstanceState?.getLong("time") ?: 0L, {}, ::finish)
        onBackPressedDispatcher.addCallback(this) {
            if (!intro.back()) finish()
        }
        setContentView(intro.root)
        val light = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK != Configuration.UI_MODE_NIGHT_YES
        WindowCompat.getInsetsController(window, intro.root).apply {
            isAppearanceLightStatusBars = light
            isAppearanceLightNavigationBars = light
        }
        ViewCompat.setOnApplyWindowInsetsListener(intro.root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            view.updatePadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
    }

    override fun onResume() {
        super.onResume()
        intro.play()
    }

    override fun onPause() {
        intro.pause()
        super.onPause()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putLong("time", intro.position)
        super.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        intro.release()
        super.onDestroy()
    }
}
