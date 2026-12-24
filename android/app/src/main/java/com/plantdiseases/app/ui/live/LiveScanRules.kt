package com.plantdiseases.app.ui.live

import android.content.Context
import androidx.annotation.StringRes
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveTuning

@StringRes
internal fun hintText(hint: Hint): Int = when (hint) {
    Hint.MORE_LIGHT -> R.string.live_scan_dark
    Hint.REDUCE_GLARE -> R.string.live_scan_bright
    Hint.CLOSER -> R.string.live_scan_closer
    Hint.HOLD_STILL -> R.string.live_scan_still
    Hint.HOLD_LEAF -> R.string.live_scan_hold_leaf
    Hint.FIT_LEAF -> R.string.live_scan_fit_leaf
    Hint.SHOW_UNDERSIDE -> R.string.live_scan_under
    Hint.SHOW_OLDER_LEAVES -> R.string.live_scan_older
    Hint.SHOW_NEWEST_LEAVES -> R.string.live_scan_newest
    Hint.SHOW_UPPER -> R.string.live_scan_upper
    Hint.SHOW_MIDDLE -> R.string.live_scan_middle
    Hint.SHOW_LOWER -> R.string.live_scan_bottom
    Hint.SHOW_LEFT -> R.string.live_scan_show_left
    Hint.SHOW_RIGHT -> R.string.live_scan_show_right
    Hint.MOVE_AROUND -> R.string.live_scan_around
    Hint.SHOW_MORE -> R.string.live_scan_show_more
    Hint.KEEP_GOING -> R.string.live_scan_continue
    Hint.FIND_LEAVES -> R.string.live_scan_find_leaves
}

/** Null when the walk has nothing to ask for: enough sides were seen. */
@StringRes
private fun walkText(direction: ArDirection): Int? = when (direction) {
    ArDirection.FIND -> R.string.live_scan_find
    ArDirection.TRACKING -> R.string.live_scan_tracking
    ArDirection.RANGE -> R.string.live_scan_range
    ArDirection.LEFT -> R.string.live_scan_left
    ArDirection.RIGHT -> R.string.live_scan_right
    ArDirection.HIGHER -> R.string.live_scan_higher
    ArDirection.LOWER -> R.string.live_scan_lower
    ArDirection.COVERED -> null
}

/**
 * The one line of advice. Light comes first, then the picture of the leaves, and only then the way
 * around the plant. A line stays long enough to be read, unless the new one is about light.
 */
internal class HintLine {
    private var shown: Int? = null
    private var since = 0L

    @StringRes
    fun next(now: Long, shot: LiveShot): Int {
        val line = shot.light?.let(::hintText) ?: line(shot)
        val light = line == R.string.live_scan_dark || line == R.string.live_scan_bright
        val held = shown
        if (held != null && line != held && !light && now - since < LiveTuning.HINT_MS) return held
        if (line != held) {
            shown = line
            since = now
        }
        return line
    }

    @StringRes
    private fun line(shot: LiveShot): Int {
        val walk = shot.walk?.let { walkText(it.direction) }
        val frame = shot.frame ?: return walk ?: R.string.live_scan_ready
        val moving = frame.hint == Hint.KEEP_GOING || frame.hint == Hint.MOVE_AROUND
        val enough = (frame.angles ?: 0) >= LiveTuning.AR_MIN_ANGLES && frame.hint == Hint.KEEP_GOING
        return if (walk != null && moving && !enough) walk else hintText(frame.hint)
    }
}

/** Offers the phone's light once the scan has asked for more light for a second, and keeps offering it. */
internal class TorchOffer {
    private var since: Long? = null
    private var offered = false

    fun update(now: Long, dark: Boolean): Boolean {
        val start = if (dark) since ?: now else null
        since = start
        if (start != null && now - start >= WAIT_MS) offered = true
        return offered
    }

    companion object {
        const val WAIT_MS = 1_000L
    }
}

/** A pass outlives a call or a look at another app. After that the plant has to be scanned again. */
internal class PauseLimit {
    private var since: Long? = null

    fun paused(now: Long) {
        since = now
    }

    /** False: the pause was too long. */
    fun resumed(now: Long): Boolean {
        val start = since
        since = null
        return start == null || now - start < KEEP_MS
    }

    companion object {
        const val KEEP_MS = 60_000L
    }
}

/** What a new user is told, and how often. */
internal class LiveIntro(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("plantdiseases_prefs", Context.MODE_PRIVATE)

    var seen: Boolean
        get() = prefs.getBoolean(KEY_SEEN, false)
        set(value) = prefs.edit().putBoolean(KEY_SEEN, value).apply()

    /** The line about the photos is on the screen for the first scans. Later it is behind the title. */
    val showsPrivacy get() = prefs.getInt(KEY_SCANS, 0) < PRIVACY_SCANS

    fun scanned() {
        if (showsPrivacy) prefs.edit().putInt(KEY_SCANS, prefs.getInt(KEY_SCANS, 0) + 1).apply()
    }

    private companion object {
        const val PRIVACY_SCANS = 3
        const val KEY_SEEN = "live_scan_intro_seen"
        const val KEY_SCANS = "live_scan_count"
    }
}
