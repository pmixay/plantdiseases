package com.plantdiseases.app.ui.live

import android.os.SystemClock
import android.view.View
import com.plantdiseases.app.data.model.StaffMe
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/** Only the shortcut can use the cache. The activity always checks again. */
internal class LiveScanGate(private val nowMs: () -> Long = SystemClock::elapsedRealtime) {
    private var allowedSession: String? = null
    private var expiresAt = 0L

    /** An open server needs no role. While it is closed the shortcut is for staff admins only. */
    suspend fun refresh(button: View, session: String?, staffMe: suspend () -> Result<StaffMe>) {
        if (LiveAccess.remembered(button.context).canScan) {
            button.visibility = View.VISIBLE
            return
        }
        button.visibility = View.GONE
        if (session != allowedSession || nowMs() >= expiresAt) allowedSession = null
        if (session.isNullOrBlank()) return
        if (allowedSession == null) {
            val staff = staffMe().getOrNull()
            currentCoroutineContext().ensureActive()
            if (!LiveAccess.remembered(button.context, staff).canScan) return
            allowedSession = session
            expiresAt = nowMs() + CACHE_MS
        }
        button.visibility = View.VISIBLE
    }

    private companion object {
        const val CACHE_MS = 5 * 60_000L
    }
}
