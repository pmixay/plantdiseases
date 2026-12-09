package com.plantdiseases.app.ui.onboarding

import android.animation.ValueAnimator
import android.view.LayoutInflater
import android.view.View
import android.view.accessibility.AccessibilityManager
import android.view.animation.LinearInterpolator
import com.plantdiseases.app.R
import com.plantdiseases.app.databinding.ActivityOnboardingIntroBinding

internal class OnboardingIntro(
    inflater: LayoutInflater,
    initialPosition: Long,
    private val onSeen: () -> Unit,
    onContinue: () -> Unit,
) {
    private val binding = ActivityOnboardingIntroBinding.inflate(inflater)
    val root: View get() = binding.root

    var position: Long = initialPosition.coerceIn(0L, DURATION_MS)
        private set

    private var scene: Scene? = null
    private val animator = ValueAnimator.ofFloat(0f, DURATION_MS.toFloat()).apply {
        duration = DURATION_MS
        interpolator = LinearInterpolator()
        addUpdateListener { render((it.animatedValue as Float).toLong()) }
    }

    init {
        render(position)
        binding.introContinue.setOnClickListener {
            if (position < DURATION_MS) onSeen()
            onContinue()
        }
    }

    fun play() {
        if (position == DURATION_MS) return
        val accessibility = root.context.getSystemService(AccessibilityManager::class.java)
        if (!ValueAnimator.areAnimatorsEnabled() || accessibility?.isTouchExplorationEnabled == true) {
            animator.cancel()
            render(DURATION_MS)
        } else if (animator.isPaused) {
            animator.resume()
        } else if (!animator.isStarted) {
            animator.currentPlayTime = position
            animator.start()
        }
    }

    fun pause() {
        if (animator.isStarted) animator.pause()
    }

    fun release() {
        animator.removeAllUpdateListeners()
        animator.cancel()
    }

    private fun render(time: Long) {
        val completed = time == DURATION_MS && position < DURATION_MS
        position = time
        binding.introArtwork.position = time
        binding.introProgress.progress = (time * 1000 / DURATION_MS).toInt()
        val current = when {
            time < FINDING_MS -> Scene.PHOTO
            time < GARDEN_MS -> Scene.FINDING
            else -> Scene.GARDEN
        }
        if (scene != current) {
            scene = current
            binding.introSceneIcon.setImageResource(current.icon)
            binding.introSceneTitle.setText(current.title)
            binding.introSceneBody.setText(current.body)
        }
        if (completed) onSeen()
    }

    private enum class Scene(val icon: Int, val title: Int, val body: Int) {
        PHOTO(R.drawable.ic_scan, R.string.intro_photo_title, R.string.intro_photo_body),
        FINDING(R.drawable.ic_search, R.string.intro_finding_title, R.string.intro_finding_body),
        GARDEN(R.drawable.ic_garden, R.string.intro_garden_title, R.string.intro_garden_body),
    }

    companion object {
        const val FINDING_MS = 2800L
        const val GARDEN_MS = 5900L
        const val DURATION_MS = 9000L
    }
}
