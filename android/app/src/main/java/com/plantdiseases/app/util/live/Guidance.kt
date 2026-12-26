package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.BlurGate
import kotlin.math.abs
import kotlin.math.sqrt

/** Crop dimensions before resizing, Laplacian variance at the BlurGate scale and mean luma in [0, 1]. */
data class Quality(val cropShortSidePx: Int, val blurVariance: Double, val exposure: Float) {
    internal val tooSmall get() = cropShortSidePx < 160
    internal val problem: Hint?
        get() = Guidance.lightingHint(exposure) ?: when {
            tooSmall -> Hint.CLOSER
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
    ZOOM_IN,
    HOLD_STILL,
    HOLD_LEAF,
    HOLD_FOR_PHOTO,
    TRY_ANGLE,
    MOVE_ASIDE,
    GO_BACK,
    FIT_LEAF,
    MORE_LIGHT,
    REDUCE_GLARE,
    KEEP_GOING,
    SHOW_MORE,
    MOVE_AROUND,
    DONE,
}

/** One leaf in view, as far as it matters for the next instruction. */
internal data class LeafSight(
    val id: Int,
    val size: Float,
    /** Why the last look could not use this leaf. Null when nothing speaks against it. */
    val problem: Hint? = null,
    /** Not cut by the edge of the screen. */
    val whole: Boolean = true,
    val collected: Boolean = false,
    val locked: Boolean = false,
    /** Collected, and photos from other sides are still missing. */
    val partial: Boolean = false,
    /** For the order of the advice only. */
    val suspicious: Boolean = false,
)

/** One instruction, and the leaf it is about when it is about a single one. */
internal data class Advice(val hint: Hint, val leafId: Int? = null)

object Guidance {
    /** Mean luma normalized to [0, 1]. Available even before finding the first leaf. */
    fun lightingHint(exposure: Float): Hint? = when {
        !exposure.isFinite() || exposure < 45f / 255f -> Hint.MORE_LIGHT
        exposure > 225f / 255f -> Hint.REDUCE_GLARE
        else -> null
    }

    /**
     * The single most useful next step. [patient] is false once a problem has lasted for a while:
     * then the same advice will not help and another way is offered. [held] is the leaf of the
     * instruction on screen, kept while it still fits so that the mark does not jump around. [away] is
     * true while a leaf that needs another side is out of view.
     */
    internal fun advise(
        leaves: List<LeafSight>,
        still: Boolean = false,
        move: Boolean = false,
        patient: Boolean = true,
        zoom: Boolean = true,
        held: Int? = null,
        away: Boolean = false,
    ): Advice {
        val tapped = leaves.firstOrNull { it.locked && !it.collected }
        val open = leaves.filter { !it.collected }
        val whole = open.filter { it.whole }
        val partial = leaves.filter { it.partial }
        return when {
            tapped != null -> Advice(
                if (tapped.whole) insist(tapped.problem ?: Hint.HOLD_LEAF, patient, zoom) else Hint.FIT_LEAF,
                tapped.id,
            )
            leaves.isEmpty() -> Advice(Hint.FIND_LEAVES)
            move -> Advice(Hint.MOVE_AROUND)
            still -> Advice(Hint.HOLD_FOR_PHOTO)
            // A leaf with nothing against it is collected within moments.
            whole.any { it.problem == null } -> Advice(Hint.KEEP_GOING)
            // One step to the side helps all of them at once.
            partial.isNotEmpty() && partial.size >= whole.size -> Advice(Hint.MOVE_ASIDE, target(partial, held).id)
            whole.isNotEmpty() -> common(whole, patient, zoom, held)
            away -> Advice(Hint.GO_BACK)
            leaves.none { it.collected } -> Advice(Hint.FIT_LEAF, (open.firstOrNull { it.id == held } ?: open.maxBy { it.size }).id)
            else -> Advice(Hint.SHOW_MORE)
        }
    }

    /** The leaf the mark is on while several need another side: the tapped one, then a suspicious one. */
    private fun target(leaves: List<LeafSight>, held: Int?): LeafSight =
        leaves.maxWith(compareBy({ it.locked }, { it.suspicious }, { it.id == held }, { it.size }))

    /** The problem most leaves share, shown on the leaf that is easiest to fix. */
    private fun common(leaves: List<LeafSight>, patient: Boolean, zoom: Boolean, held: Int?): Advice {
        val (problem, same) = leaves.groupBy { it.problem ?: Hint.KEEP_GOING }.entries
            .maxWith(compareBy({ it.value.size }, { group -> group.value.maxOf { it.size } }))
        val leaf = same.firstOrNull { it.id == held } ?: same.maxBy { it.size }
        return Advice(insist(problem, patient, zoom), leaf.id)
    }

    private fun insist(problem: Hint, patient: Boolean, zoom: Boolean): Hint = when {
        patient -> problem
        problem == Hint.HOLD_STILL -> Hint.TRY_ANGLE
        problem == Hint.CLOSER && zoom -> Hint.ZOOM_IN
        else -> problem
    }
}

/** Keeps an instruction on screen long enough to be read. */
internal class AdviceHold {
    private var since = 0L
    var shown: Advice? = null
        private set

    /** [now] is the time of the update. An [urgent] change does not wait. */
    fun next(wanted: Advice, now: Long, urgent: Boolean = false): Advice {
        val current = shown
        if (current == wanted) return wanted
        if (current != null && !urgent && now - since < HOLD_MS) return current
        // The same words on another leaf are not a new text to read.
        if (current?.hint != wanted.hint) since = now
        shown = wanted
        return wanted
    }

    companion object {
        const val HOLD_MS = 1_200L
    }
}
