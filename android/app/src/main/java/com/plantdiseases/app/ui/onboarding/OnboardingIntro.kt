package com.plantdiseases.app.ui.onboarding

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.AlertDialog
import android.graphics.drawable.GradientDrawable
import android.view.LayoutInflater
import android.view.View
import android.view.accessibility.AccessibilityManager
import android.view.animation.LinearInterpolator
import android.widget.LinearLayout
import com.plantdiseases.app.R
import com.plantdiseases.app.databinding.ActivityOnboardingIntroBinding

internal enum class TourPage(val step: Int, val header: Int, val action: Int, val icon: Int = 0) {
    WELCOME(0, R.string.app_name, R.string.tour_start),
    CAMERA(1, R.string.tour_photo, R.string.tour_scan, R.drawable.ic_scan),
    RESULT(1, R.string.tour_result, R.string.tour_ask, R.drawable.ic_doctor_chat),
    DOCTOR(2, R.string.tour_doctor, R.string.tour_send, R.drawable.ic_send),
    ADVICE(2, R.string.tour_doctor, R.string.tour_add, R.drawable.ic_garden),
    ROOM(3, R.string.garden_title, R.string.tour_save, R.drawable.ic_check),
    GARDEN(3, R.string.garden_title, R.string.tour_make, R.drawable.ic_community),
    DRAFT(4, R.string.tour_compose, R.string.tour_show, R.drawable.ic_comment),
    THREAD(5, R.string.tour_forum, R.string.tour_finish),
}

/** Local walkthrough. No camera, network, garden mutations or consent writes. */
internal class OnboardingIntro(
    private val inflater: LayoutInflater,
    initialPosition: Long,
    private val onSeen: () -> Unit,
    private val onContinue: () -> Unit,
) {
    private val binding = ActivityOnboardingIntroBinding.inflate(inflater)
    val root: View get() = binding.root
    private val context = root.context
    private val stage = binding.introStage
    private var dialog: AlertDialog? = null
    private var closed = false
    private var animator: ValueAnimator? = null
    internal var page = TourPage.entries.getOrNull((initialPosition and 15).toInt()) ?: TourPage.WELCOME
        private set
    private var choices = (initialPosition shr 4).toInt() and 8191
    private val music = TourMusic(binding.introAudio, initialPosition and MUTED != 0L)
    val position: Long get() = page.ordinal.toLong() or (choices.toLong() shl 4) or (if (music.muted) MUTED else 0L)
    private companion object {
        const val MUTED = 1L shl 17
    }

    private val segments = List(6) {
        View(context).also { v ->
            val gap = (2 * context.resources.displayMetrics.density).toInt()
            binding.introProgress.addView(v, LinearLayout.LayoutParams(0, -1, 1f).apply { setMargins(gap, 0, gap, 0) })
        }
    }

    private var content = makePage()

    init {
        updateBar()
        attachPage()
        binding.introContinue.setOnClickListener { next() }
        binding.introSkip.setOnClickListener {
            if (page == TourPage.THREAD) {
                choices = 0
                navigate(TourPage.WELCOME)
            } else {
                finish()
            }
        }
        binding.introBack.setOnClickListener {
            if (!back()) {
                dialog = AlertDialog.Builder(context)
                    .setTitle(R.string.tour_about)
                    .setMessage(context.getString(R.string.tour_info) + "\n\n" + context.getString(R.string.tour_sources))
                    .setPositiveButton(android.R.string.ok, null).show()
            }
        }
    }

    private fun makePage() = TourContent(inflater, page, choices, ::next) { flag, selected ->
        choices = if (selected) choices or flag else choices and flag.inv()
    }

    private fun attachPage() {
        val camera = page == TourPage.CAMERA
        val params = android.widget.FrameLayout.LayoutParams(-1, -1)
        val button = binding.introContinue
        if (!camera) {
            val lp = button.layoutParams as android.view.ViewGroup.MarginLayoutParams
            val width = (stage.width.takeIf { it > 0 } ?: context.resources.displayMetrics.widthPixels) - lp.leftMargin - lp.rightMargin
            button.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY), View.MeasureSpec.UNSPECIFIED)
            params.bottomMargin = button.measuredHeight + lp.topMargin + lp.bottomMargin
        }
        stage.addView(content.root, params)
    }

    private fun updateBar() {
        binding.introContinue.visibility = if (page == TourPage.CAMERA) View.INVISIBLE else View.VISIBLE
        val first = page == TourPage.WELCOME
        binding.introHeader.setText(page.header)
        binding.introBack.setImageResource(if (first) R.drawable.ic_info_outline else R.drawable.ic_back)
        binding.introBack.contentDescription = context.getString(if (first) R.string.tour_about else R.string.tour_back)
        binding.introSkip.setText(if (page == TourPage.THREAD) R.string.tour_start_over else R.string.tour_skip)
        binding.introContinue.setText(page.action)
        binding.introContinue.setIconResource(page.icon)
        segments.forEachIndexed { index, view ->
            view.background = GradientDrawable().apply {
                cornerRadius = 30f
                setColor(
                    context.getColor(
                        if (index <= page.step) R.color.primary else R.color.surface_container
                    )
                )
            }
        }
    }

    private fun finish() {
        if (closed) return
        closed = true
        music.release()
        onSeen()
        onContinue()
    }

    private fun next() {
        if (closed || animator != null) return
        if (page == TourPage.THREAD) finish() else navigate(TourPage.entries[page.ordinal + 1])
    }

    fun back(): Boolean {
        animator?.end()
        if (page == TourPage.WELCOME) return false
        navigate(TourPage.entries[page.ordinal - 1])
        return true
    }

    private fun navigate(target: TourPage) {
        animator?.end()
        val previous = content
        previous.dismiss()
        val scan = page == TourPage.CAMERA && target == TourPage.RESULT
        val forward = target.ordinal > page.ordinal
        val sameStep = page.step == target.step
        page = target
        content = makePage()
        attachPage()
        val reader = context.getSystemService(AccessibilityManager::class.java)
        if (!ValueAnimator.areAnimatorsEnabled() || reader?.isTouchExplorationEnabled == true || stage.width == 0) {
            updateBar()
            stage.removeView(previous.root)
            return
        }
        val transition = ValueAnimator.ofFloat(0f, 1f)
        animator = transition
        val offset = (if (forward) 1f else -1f) * stage.width
        val current = content
        previous.root.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        current.root.alpha = 0f
        transition.duration = if (scan) 1280 else 540
        transition.interpolator = LinearInterpolator()
        var barUpdated = false
        transition.addUpdateListener {
            val p = it.animatedFraction
            if (scan) previous.finder?.sweep = (p / .55f).coerceAtMost(1f)
            val u = if (scan) ((p - .52f) / .48f).coerceIn(0f, 1f) else p
            val v = u * u * (3 - 2 * u)
            if (!barUpdated && u >= .40f) {
                updateBar()
                barUpdated = true
            }
            if (previous.finder != null) previous.root.alpha = (1f - u * 1.7f).coerceAtLeast(0f)
            previous.root.translationX = if (sameStep) 0f else -offset * v * .24f
            current.root.translationX = if (sameStep) 0f else offset * (1 - v)
            current.root.alpha = if (sameStep) v else 1f
            current.panel.translationY = if (sameStep) (1 - v) * 36f * root.resources.displayMetrics.density else 0f
            binding.introContinue.alpha = if (target == TourPage.CAMERA) {
                (1f - u * 2.5f).coerceAtLeast(0f)
            } else if (previous.finder != null) {
                ((u - .4f) / .6f).coerceIn(0f, 1f)
            } else {
                .55f + .45f * (kotlin.math.abs(u - .4f) / .4f).coerceAtMost(1f)
            }
        }
        transition.addListener(object : AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: Animator) {
                if (!barUpdated) updateBar()
                stage.removeView(previous.root)
                current.root.alpha = 1f
                current.root.translationX = 0f
                current.panel.translationY = 0f
                binding.introContinue.alpha = 1f
                animator = null
            }
        })
        transition.start()
    }

    fun play() {
        if (!closed) music.resume()
    }

    fun pause() {
        music.pause()
        animator?.end()
    }

    fun release() {
        closed = true
        music.release()
        animator?.end()
        content.dismiss()
        dialog?.dismiss()
    }
}
