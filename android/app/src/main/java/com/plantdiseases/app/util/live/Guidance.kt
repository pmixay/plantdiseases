package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.BlurGate
import kotlin.math.abs
import kotlin.math.sqrt

/** Crop dimensions before resizing, Laplacian variance at the BlurGate scale and mean luma in [0, 1]. */
data class Quality(val cropShortSidePx: Int, val blurVariance: Double, val exposure: Float) {
    internal val problem: Hint?
        get() = Guidance.lightingHint(exposure) ?: when {
            cropShortSidePx < 160 -> Hint.CLOSER
            !blurVariance.isFinite() || blurVariance < BlurGate.VARIANCE_LAPLACIAN_FLOOR -> Hint.HOLD_STILL
            else -> null
        }

    val usable: Boolean get() = problem == null

    /** Saturate the quality factors so one unusually high-contrast frame cannot dominate. */
    internal val weight: Float
        get() {
            if (!usable) return 0f
            val size = (cropShortSidePx / 320f).coerceAtMost(1f)
            val focus = sqrt(blurVariance / (4 * BlurGate.VARIANCE_LAPLACIAN_FLOOR)).coerceAtMost(1.0)
            val light = 1f - abs(exposure - 0.5f)
            return size * focus.toFloat() * light
        }
}

enum class Hint {
    FIND_LEAVES,
    CLOSER,
    HOLD_STILL,
    MORE_LIGHT,
    REDUCE_GLARE,
    KEEP_GOING,
    SHOW_UNDERSIDE,
    SHOW_OLDER_LEAVES,
    SHOW_NEWEST_LEAVES,
}

object Guidance {
    const val MIN_COVERAGE = 0.70f

    /** Mean luma normalized to [0, 1]. Available even before finding the first leaf. */
    fun lightingHint(exposure: Float): Hint? = when {
        !exposure.isFinite() || exposure < 45f / 255f -> Hint.MORE_LIGHT
        exposure > 225f / 255f -> Hint.REDUCE_GLARE
        else -> null
    }

    fun hint(leafCount: Int, quality: Quality? = null, verdict: LeafVerdict? = null): Hint {
        val problem = quality?.problem
        if (problem == Hint.MORE_LIGHT || problem == Hint.REDUCE_GLARE) return problem
        if (leafCount <= 0) return Hint.FIND_LEAVES
        if (problem != null) return problem
        if (verdict?.state != LeafState.UNSURE || verdict.finished) return Hint.KEEP_GOING

        val top = verdict.probabilities.entries.sortedByDescending { it.value }.take(2).map { it.key }
        return when {
            "pests" in top -> Hint.SHOW_UNDERSIDE
            "leaf_scorch_underwatering" in top && "nutrient_deficiency" in top -> Hint.SHOW_OLDER_LEAVES
            "viral_disease" in top -> Hint.SHOW_NEWEST_LEAVES
            else -> Hint.KEEP_GOING
        }
    }

    /** Null coverage means a 2D session. A pass never ends because time elapsed. */
    fun shouldStop(leaves: Collection<LeafVerdict>, coverageFraction: Float? = null): Boolean {
        if (coverageFraction != null && coverageFraction !in MIN_COVERAGE..1f) return false
        return leaves.isNotEmpty() && leaves.all { it.finished }
    }

    /** Progress for the scan bar. AR coverage is capped at [MIN_COVERAGE]. */
    fun progressFraction(finishedLeaves: Int, foundLeaves: Int, coverageFraction: Float? = null): Float {
        val leaves = if (foundLeaves <= 0) 0f else (finishedLeaves.toFloat() / foundLeaves).coerceIn(0f, 1f)
        val coverage = coverageFraction?.let { (it / MIN_COVERAGE).coerceIn(0f, 1f) }
        return minOf(leaves, coverage ?: 1f)
    }
}
