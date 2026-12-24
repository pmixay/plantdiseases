package com.plantdiseases.app.ui.live

import android.content.Context
import com.plantdiseases.app.data.model.StaffMe
import com.plantdiseases.app.util.ModelFamilyPrefs

internal fun StaffMe?.admitsLiveScan(): Boolean = this != null && available && isAdmin

/**
 * Who sees which part of the live scan. It only keeps controls that cannot work off the screen:
 * the server checks every request itself.
 */
internal data class LiveAccess(
    /** The server lets everyone scan, guests included. */
    val open: Boolean,
    val staff: StaffMe? = null,
) {
    /** The debug panel and the JSON report. */
    val staffTools get() = staff.admitsLiveScan()

    /** The entry on the camera screen, and the scan screen behind it. */
    val canScan get() = open || staffTools

    companion object {
        /** With the server's last known answer, so that the entry does not blink and works offline. */
        fun remembered(context: Context, staff: StaffMe? = null) =
            LiveAccess(ModelFamilyPrefs.liveScanOpen(context), staff)
    }
}
