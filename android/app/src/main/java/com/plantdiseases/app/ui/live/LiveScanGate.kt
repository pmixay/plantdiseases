package com.plantdiseases.app.ui.live

import android.os.SystemClock
import android.view.View
import androidx.core.view.isVisible
import com.plantdiseases.app.data.model.StaffMe
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

internal fun StaffMe?.admitsLiveScan(): Boolean = this != null && available && isAdmin

/** Not the entry rule: the session report with its metrics stays with admins once the scan is for everybody. */
internal fun StaffMe?.seesLiveReport(): Boolean = this != null && available && isAdmin

/** Only the shortcut can use the cache. The activity always checks again. */
internal class LiveScanGate(private val nowMs: () -> Long = SystemClock::elapsedRealtime) {
    private var allowedSession: String? = null
    private var expiresAt = 0L

    suspend fun refresh(button: View, session: String?, staffMe: suspend () -> Result<StaffMe>) {
        // The button stays while an admitted account is asked again, so it does not blink on each return.
        val known = !session.isNullOrBlank() && session == allowedSession
        button.isVisible = known
        if (!known) allowedSession = null
        if (session.isNullOrBlank() || (known && nowMs() < expiresAt)) return
        val staff = staffMe().getOrNull()
        currentCoroutineContext().ensureActive()
        val admitted = staff.admitsLiveScan()
        allowedSession = session.takeIf { admitted }
        expiresAt = nowMs() + CACHE_MS
        button.isVisible = admitted
    }

    private companion object {
        const val CACHE_MS = 5 * 60_000L
    }
}
