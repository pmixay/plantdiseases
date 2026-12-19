package com.plantdiseases.app.ui.live

import android.os.SystemClock
import android.view.View
import com.plantdiseases.app.data.model.StaffMe
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

internal fun StaffMe?.admitsLiveScan(): Boolean = this != null && available && isAdmin

/** Only the shortcut can use the cache. The activity always checks again. */
internal class LiveScanGate(private val nowMs: () -> Long = SystemClock::elapsedRealtime) {
    private var allowedSession: String? = null
    private var expiresAt = 0L

    suspend fun refresh(button: View, session: String?, staffMe: suspend () -> Result<StaffMe>) {
        button.visibility = View.GONE
        if (session != allowedSession || nowMs() >= expiresAt) allowedSession = null
        if (session.isNullOrBlank()) return
        if (allowedSession == null) {
            val staff = staffMe().getOrNull()
            currentCoroutineContext().ensureActive()
            if (!staff.admitsLiveScan()) return
            allowedSession = session
            expiresAt = nowMs() + CACHE_MS
        }
        button.visibility = View.VISIBLE
    }

    private companion object {
        const val CACHE_MS = 5 * 60_000L
    }
}
