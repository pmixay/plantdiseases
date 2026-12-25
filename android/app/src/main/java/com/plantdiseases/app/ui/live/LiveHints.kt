package com.plantdiseases.app.ui.live

import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.AdviceHold
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveFrame

/** The instruction under the picture. */
internal fun Hint.line(): Int = when (this) {
    Hint.FIND_LEAVES -> R.string.live_scan_find_leaves
    Hint.CLOSER -> R.string.live_scan_closer
    Hint.ZOOM_IN -> R.string.live_scan_zoom
    Hint.HOLD_STILL -> R.string.live_scan_still
    Hint.HOLD_LEAF -> R.string.live_scan_hold_leaf
    Hint.HOLD_FOR_PHOTO -> R.string.live_scan_hold_photo
    Hint.TRY_ANGLE -> R.string.live_scan_angle
    Hint.MOVE_ASIDE -> R.string.live_scan_side
    Hint.GO_BACK -> R.string.live_scan_go_back
    Hint.FIT_LEAF -> R.string.live_scan_fit_leaf
    Hint.MORE_LIGHT -> R.string.live_scan_dark
    Hint.REDUCE_GLARE -> R.string.live_scan_bright
    Hint.KEEP_GOING -> R.string.live_scan_keep_going
    Hint.SHOW_MORE -> R.string.live_scan_show_more
    Hint.MOVE_AROUND -> R.string.live_scan_around
    Hint.DONE -> R.string.live_scan_done
}

/** The same thing in one or two words, next to the leaf it is about. */
internal fun Hint.pill(): Int? = when (this) {
    Hint.CLOSER -> R.string.live_pill_closer
    Hint.ZOOM_IN -> R.string.live_pill_zoom
    Hint.HOLD_STILL, Hint.HOLD_LEAF -> R.string.live_pill_still
    Hint.TRY_ANGLE, Hint.MOVE_ASIDE -> R.string.live_pill_angle
    Hint.FIT_LEAF -> R.string.live_pill_fit
    Hint.MORE_LIGHT -> R.string.live_pill_dark
    Hint.REDUCE_GLARE -> R.string.live_pill_glare
    else -> null
}

/**
 * One line for the whole screen. The pass knows the leaves, the AR scene knows whether it still
 * follows the plant and which way around it helps, and [light] is about the whole picture.
 */
internal fun liveLine(frame: LiveFrame, ar: ArProgress?, light: Hint?): Int = when {
    frame.complete -> Hint.DONE.line()
    ar?.direction == ArDirection.TRACKING -> R.string.live_scan_ar_tracking
    // A picture that is too dark hides the leaves, so asking for leaves would not help.
    frame.leaves.isEmpty() && light != null -> light.line()
    frame.hint == Hint.MOVE_AROUND -> when (ar?.direction) {
        ArDirection.LEFT -> R.string.live_scan_around_left
        ArDirection.RIGHT -> R.string.live_scan_around_right
        ArDirection.RANGE -> R.string.live_scan_ar_range
        else -> frame.hint.line()
    }
    else -> frame.hint.line()
}

/**
 * Keeps a line on screen long enough to read it. The pass holds its own hints already, but AR and
 * the light change the line too.
 */
internal class LineHold {
    private var shown: Int? = null
    private var since = 0L

    /** An [urgent] change, such as the end of the pass or an answer to a tap, does not wait. */
    fun next(wanted: Int, now: Long, urgent: Boolean = false): Int {
        val current = shown
        if (current == wanted) return wanted
        if (current != null && !urgent && now - since < AdviceHold.HOLD_MS) return current
        since = now
        shown = wanted
        return wanted
    }
}
