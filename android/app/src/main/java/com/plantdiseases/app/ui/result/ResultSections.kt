package com.plantdiseases.app.ui.result

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.view.animation.DecelerateInterpolator
import android.widget.LinearLayout
import android.widget.TextView
import androidx.annotation.StringRes
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.plantdiseases.app.R
import com.plantdiseases.app.util.DiseaseLabels

// Pieces of the result page that a photo scan and a live scan render the same way.
// The verdict colours are in ResultLook.

/**
 * Title and body for the most important pipeline warning, or null when there
 * is nothing to add. Confidence warnings belong to the verdict card.
 * Priority: offline, blur, not-a-leaf gate, uncertain healthy or disease
 * suspected, viral caveat.
 */
internal fun pipelineWarning(context: Context, all: List<String>, isRu: Boolean): Pair<String, String>? {
    // The server flags a healthy top-1 under its confidence floor as
    // `low_confidence`; the plant then does not "look mostly healthy".
    val weakVerdict = "low_confidence" in all || "very_low_confidence" in all
    // The class name is dynamic, so this warning matches by prefix.
    val suspected = all.firstOrNull { it.startsWith("disease_suspected:") }
        ?.substringAfter(":")
        ?.let { DiseaseLabels.displayName(it, isRu) ?: it }
    fun text(@StringRes title: Int, @StringRes body: Int) = context.getString(title) to context.getString(body)
    return when {
        // The offline model has no detector or post-processing behind it.
        "offline_aqua" in all -> text(R.string.warning_offline_scan_title, R.string.warning_offline_scan)
        "blurry_image" in all -> text(R.string.warning_blurry_image_title, R.string.warning_blurry_image)
        "nap_ood_gated" in all -> text(R.string.warning_nap_ood_gated_title, R.string.warning_nap_ood_gated)
        suspected != null && weakVerdict ->
            context.getString(R.string.warning_uncertain_healthy_title) to
                context.getString(R.string.warning_uncertain_healthy_suspected, suspected)
        suspected != null ->
            context.getString(R.string.warning_disease_suspected_title) to
                context.getString(R.string.warning_disease_suspected, suspected)
        "views_disagree" in all ->
            text(R.string.warning_views_disagree_title, R.string.warning_views_disagree)
        "uncertain_healthy" in all ->
            text(R.string.warning_uncertain_healthy_title, R.string.warning_uncertain_healthy)
        "viral_variegation_caveat" in all ->
            text(R.string.warning_viral_variegation_title, R.string.warning_viral_variegation)
        else -> null
    }
}

/** Fill this column with the top three classes. Returns false when there are none. */
internal fun LinearLayout.showAlternatives(probabilities: Map<String, Float>, isRu: Boolean): Boolean {
    removeAllViews()
    val density = resources.displayMetrics.density
    fun dp(value: Int) = (value * density).toInt()
    val top = probabilities.entries.sortedByDescending { it.value }.take(3)
    top.forEachIndexed { index, entry ->
        val isMain = index == 0
        val percent = (entry.value * 100).toInt()
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { if (index > 0) topMargin = dp(12) }
        }
        val nameRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        nameRow.addView(
            TextView(context).apply {
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                text = DiseaseLabels.displayName(entry.key, isRu) ?: entry.key
                textSize = if (isMain) 14f else 13f
                setTextColor(context.getColor(R.color.on_surface))
                if (isMain) typeface = Typeface.DEFAULT_BOLD
            },
        )
        nameRow.addView(
            TextView(context).apply {
                text = context.getString(R.string.confidence_format, percent)
                textSize = if (isMain) 14f else 13f
                setTextColor(context.getColor(if (isMain) R.color.primary else R.color.on_surface))
                if (isMain) typeface = Typeface.DEFAULT_BOLD
            },
        )
        val bar = LinearProgressIndicator(context).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(4) }
            trackCornerRadius = dp(4)
            // No stop dot and no gap: near 100% they read as a doubled dot.
            trackStopIndicatorSize = 0
            indicatorTrackGapSize = 0
            trackThickness = if (isMain) dp(8) else dp(6)
            setIndicatorColor(context.getColor(if (isMain) R.color.primary else R.color.primary_light))
            trackColor = context.getColor(R.color.surface_variant)
        }
        bar.fillTo(percent, durationMs = 600, delayMs = index * 150L)
        row.addView(nameRow)
        row.addView(bar)
        addView(row)
    }
    return top.isNotEmpty()
}

internal fun LinearProgressIndicator.fillTo(percent: Int, durationMs: Long = 800, delayMs: Long = 0) {
    max = 100
    progress = 0
    ValueAnimator.ofInt(0, percent).apply {
        duration = durationMs
        startDelay = delayMs
        interpolator = DecelerateInterpolator(2.5f)
        addUpdateListener { progress = it.animatedValue as Int }
    }.start()
}

/** The staggered entry of the visible result cards. */
internal fun List<View>.slideCardsIn() {
    filter { it.visibility == View.VISIBLE }.forEachIndexed { index, view ->
        view.translationY = 100f
        view.alpha = 0f
        view.animate()
            .translationY(0f)
            .alpha(1f)
            .setDuration(400)
            .setStartDelay((index * 80).toLong())
            .setInterpolator(DecelerateInterpolator())
            .start()
    }
}
