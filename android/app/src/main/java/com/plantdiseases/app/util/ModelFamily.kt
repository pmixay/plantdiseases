package com.plantdiseases.app.util

import android.content.Context
import com.plantdiseases.app.data.model.AnalysisAbstentionReasons

/**
 * The three model tiers. The app picks one on its own (see [ModelSelector]);
 * there is no user-facing picker.
 *
 * - [AQUA]    runs entirely on-device (TFLite), so it works with no server
 *             connection. Lighter/faster, slightly lower accuracy.
 * - [GAMMA]   the default server model, the balance of cost and accuracy.
 * - [FRONTIER] a high-capacity server model, offered as a re-check of an
 *             uncertain result. Its server inference is gated off by default
 *             (no GPU host); the app enables the re-check only when
 *             /api/capabilities reports it.
 *
 * The [id] string is the canonical wire value sent as ``?family=`` and read
 * from ``classes.json -> model_family`` server-side. Keep it in sync with the
 * server's ``KNOWN_FAMILIES``.
 */
enum class ModelFamily(
    val id: String,
    /** True when the model runs in the app rather than on the server. */
    val onDevice: Boolean,
) {
    AQUA(id = "aqua", onDevice = true),
    GAMMA(id = "gamma", onDevice = false),
    FRONTIER(id = "frontier", onDevice = false),
    ;

    companion object {
        val DEFAULT = GAMMA

        fun fromId(id: String?): ModelFamily =
            entries.firstOrNull { it.id.equals(id, ignoreCase = true) } ?: DEFAULT
    }
}

/**
 * Chooses the model tier for the user. Pure functions, so the rules are
 * unit-tested without Android.
 */
object ModelSelector {
    /** Persisted on a scan that the frontier tier produced (see ScanRepository),
     *  so its result is not offered the same re-check again. */
    const val SERVED_FRONTIER_MARKER = "served_family:frontier"

    /** Same threshold as the result screen's low-confidence fallback. */
    private const val LOW_CONFIDENCE = 0.5f

    /**
     * The family a new scan runs on: the on-device model when the app is
     * offline and has it installed, the default server model otherwise.
     * Offline without the on-device model, scanning is refused upstream.
     */
    fun forScan(online: Boolean, aquaInstalled: Boolean): ModelFamily =
        if (!online && aquaInstalled) ModelFamily.AQUA else ModelFamily.DEFAULT

    /**
     * Whether a finished result should offer a re-check with [ModelFamily.FRONTIER].
     *
     * Offered for an uncertain server result: low or very low confidence, a
     * conformal set of two or more classes, an "uncertain healthy" or "disease
     * suspected" verdict, or an inconclusive rejection. Not offered when a
     * bigger model is not the fix: a blurry photo (retake it), a natural
     * not-a-plant verdict, an offline result (its upgrade is the online
     * default model), or a result frontier already produced.
     */
    fun offersFrontier(
        warnings: List<String>,
        abstentionReason: String?,
        confidence: Float,
        predictionSetSize: Int,
    ): Boolean {
        if ("offline_aqua" in warnings || SERVED_FRONTIER_MARKER in warnings) return false
        if (abstentionReason != null) {
            return abstentionReason != AnalysisAbstentionReasons.IMAGE_QUALITY &&
                abstentionReason != AnalysisAbstentionReasons.NOT_A_PLANT
        }
        return "very_low_confidence" in warnings ||
            "low_confidence" in warnings ||
            confidence < LOW_CONFIDENCE ||
            predictionSetSize >= 2 ||
            "uncertain_healthy" in warnings ||
            warnings.any { it.startsWith("disease_suspected:") }
    }
}

/**
 * Last-known server capabilities, so the screens can draw the frontier
 * re-check button and the live scan entry at once, even offline.
 */
object ModelFamilyPrefs {
    private const val PREFS_NAME = "plantdiseases_model"
    private const val KEY_FRONTIER_AVAILABLE = "frontier_available"
    private const val KEY_LIVE_SCAN_OPEN = "live_scan_open"

    /** The manual picker's old choice; read by nothing, removed on first sync. */
    private const val KEY_RETIRED_SELECTED = "selected_family"

    /** Last-known frontier availability from /api/capabilities. Defaults to
     *  false so a never-synced client keeps the re-check disabled. */
    fun frontierAvailable(context: Context): Boolean =
        prefs(context).getBoolean(KEY_FRONTIER_AVAILABLE, false)

    fun setFrontierAvailable(context: Context, available: Boolean) {
        prefs(context).edit()
            .putBoolean(KEY_FRONTIER_AVAILABLE, available)
            .remove(KEY_RETIRED_SELECTED)
            .apply()
    }

    /** Whether the server last said that everybody may run a live scan. */
    fun liveScanOpen(context: Context): Boolean =
        prefs(context).getBoolean(KEY_LIVE_SCAN_OPEN, false)

    fun setLiveScanOpen(context: Context, open: Boolean) {
        prefs(context).edit().putBoolean(KEY_LIVE_SCAN_OPEN, open).apply()
    }

    private fun prefs(context: Context) = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
}
