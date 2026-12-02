package com.plantdiseases.app.billing

/**
 * The price preview has its own profile entry. The feature gate stays off,
 * so the preview does not restrict any existing tools.
 */
object ProUi {
    const val ENABLED = false
    const val PREVIEW_VISIBLE = true

    /** The gate as screens apply it: every feature is open until PRO is offered. */
    fun allows(
        state: EntitlementState,
        feature: ProFeature,
        offered: Boolean = ENABLED,
    ): Boolean = !offered || EntitlementPolicy.allows(state, feature)
}
