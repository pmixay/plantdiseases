package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.BlurGate
import kotlin.math.abs
import kotlin.math.sqrt

/** Crop dimensions before resizing, Laplacian variance at the BlurGate scale and mean luma in [0, 1]. */
data class Quality(val cropShortSidePx: Int, val blurVariance: Double, val exposure: Float) {
    internal val tooSmall get() = cropShortSidePx < LiveTuning.PHOTO_MIN_SIDE
    internal val problem: Hint?
        get() = Guidance.lightingHint(exposure) ?: when {
            tooSmall -> Hint.CLOSER
            !blurVariance.isFinite() || blurVariance < BlurGate.VARIANCE_LAPLACIAN_FLOOR -> Hint.HOLD_STILL
            else -> null
        }

    val usable: Boolean get() = problem == null

    /** The weight of this look among a leaf's votes. */
    internal val weight: Float get() = score(LiveTuning.VOTE_GOOD_SIDE)

    /** The same for the photo to send, where more pixels help for longer. */
    internal val photoRank: Float get() = score(LiveTuning.PHOTO_GOOD_SIDE)

    /** Saturate the quality factors so one unusually high-contrast frame cannot dominate. */
    private fun score(goodSide: Int): Float {
        if (!usable) return 0f
        val size = (cropShortSidePx / goodSide.toFloat()).coerceAtMost(1f)
        val focus = sqrt(blurVariance / (4 * BlurGate.VARIANCE_LAPLACIAN_FLOOR)).coerceAtMost(1.0)
        val light = 1f - abs(exposure - 0.5f)
        return size * focus.toFloat() * light
    }
}

enum class Hint {
    FIND_LEAVES,
    CLOSER,
    HOLD_STILL,
    HOLD_LEAF,
    FIT_LEAF,
    MORE_LIGHT,
    REDUCE_GLARE,
    KEEP_GOING,
    SHOW_UNDERSIDE,
    SHOW_OLDER_LEAVES,
    SHOW_NEWEST_LEAVES,
    SHOW_UPPER,
    SHOW_MIDDLE,
    SHOW_LOWER,
    SHOW_LEFT,
    SHOW_RIGHT,
    MOVE_AROUND,
    SHOW_MORE,
}

object Guidance {
    /** Mean luma normalized to [0, 1]. Available even before finding the first leaf. */
    fun lightingHint(exposure: Float): Hint? = when {
        !exposure.isFinite() || exposure < 45f / 255f -> Hint.MORE_LIGHT
        exposure > 225f / 255f -> Hint.REDUCE_GLARE
        else -> null
    }

    fun hint(leafCount: Int, quality: Quality? = null, verdict: LeafVerdict? = null, sinceFirstViewMs: Long = 0L): Hint {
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
            verdict.independentViews == 1 && sinceFirstViewMs < 1_200L -> Hint.HOLD_LEAF
            else -> Hint.KEEP_GOING
        }
    }

    /** Leaves lead. In AR the walk around the plant can hold the ring back. An open question keeps it below full. */
    internal fun progress(finishedLeaves: Int, target: Int, angles: Int?, covered: Boolean): Float {
        if (target <= 0) return 0f
        val leaves = (finishedLeaves.toFloat() / target).coerceIn(0f, 1f)
        val walk = angles?.let { (it.toFloat() / LiveTuning.AR_MIN_ANGLES).coerceIn(0f, 1f) } ?: 1f
        return minOf(leaves, walk, if (covered) 1f else 0.99f)
    }
}

/** Shows one hint long enough to read it. A new one about light does not wait. */
internal class HintPace {
    private var shown: Hint? = null
    private var since = 0L

    fun next(hint: Hint, now: Long): Hint {
        val held = shown
        val light = hint == Hint.MORE_LIGHT || hint == Hint.REDUCE_GLARE
        if (held == null || (hint != held && (light || now - since >= LiveTuning.HINT_MS))) {
            shown = hint
            since = now
            return hint
        }
        return held
    }
}
