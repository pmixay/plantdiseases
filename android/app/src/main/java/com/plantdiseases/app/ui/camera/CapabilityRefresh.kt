package com.plantdiseases.app.ui.camera

import android.os.SystemClock

/**
 * When the scan tab asks the server again what it can do. The tab outlives many visits, and the live
 * scan can be opened, closed or missed offline in the meantime.
 */
internal class CapabilityRefresh(private val nowMs: () -> Long = SystemClock::elapsedRealtime) {
    private var answeredMs: Long? = null
    private var wasOnline = true

    fun answered() {
        answeredMs = nowMs()
    }

    /** For every return to the tab and every change of the network. [asking] is true while a request runs. */
    fun isDue(online: Boolean, asking: Boolean): Boolean {
        val back = online && !wasOnline
        wasOnline = online
        val answered = answeredMs
        val old = answered == null || nowMs() - answered >= MAX_AGE_MS
        // A request from before the network was back will hardly get its answer.
        return back || (online && old && !asking)
    }

    private companion object {
        const val MAX_AGE_MS = 5 * 60_000L
    }
}
