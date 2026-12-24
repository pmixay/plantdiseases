package com.plantdiseases.app.ui.live

import android.content.Context
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.util.ModelFamilyPrefs

/**
 * Who may start a live scan: everybody on a server that is [open], staff admins on any. It only keeps
 * controls that cannot work off the screen, the server checks every request itself.
 */
internal data class LiveAccess(val open: Boolean, val staff: StaffMe? = null) {
    val canScan get() = open || staff.admitsLiveScan()

    companion object {
        /** With what the server last said, so that the entry does not blink and shows offline. */
        fun remembered(context: Context, staff: StaffMe? = null) =
            LiveAccess(ModelFamilyPrefs.liveScanOpen(context), staff)

        /**
         * The answer for the camera screen, or null while nobody can say. A missing answer never turns
         * into a refusal: [open] is null when the server did not say whom the scan is for, and [role]
         * is null for a guest, who has none to ask for.
         */
        fun decide(owner: LiveOwner?, state: AuthState, open: Boolean?, role: Result<StaffMe>?): LiveAccess? {
            val access = LiveAccess(open == true, role?.getOrNull())
            val unsure = open == null || role?.isFailure == true || state is AuthState.Unavailable
            return access.takeIf { owner != null && (it.canScan || !unsure) }
        }
    }
}

/** Whose pass it is: the account [session] that opened the camera, or a guest without one. */
internal data class LiveOwner(val session: String?) {
    companion object {
        /** Null while an account that cannot be read right now would look like a guest. */
        fun of(state: AuthState): LiveOwner? = when (state) {
            is AuthState.Authenticated -> LiveOwner(state.session.sessionId)
            is AuthState.Unavailable -> state.lastAuthenticated?.let { LiveOwner(it.session.sessionId) }
            // After Android removed the app, the account is still being read.
            AuthState.Restoring -> null
            AuthState.Guest, is AuthState.ProfileRequired -> LiveOwner(null)
        }
    }
}

internal fun StaffMe?.admitsLiveScan(): Boolean = this != null && available && isAdmin

/** Not the entry rule: the session report with its metrics stays with admins when the scan is for everybody. */
internal fun StaffMe?.seesLiveReport(): Boolean = this != null && available && isAdmin
