package com.plantdiseases.app.billing

/**
 * The existing plan gates and catalog preview can run independently of checkout.
 * While [PAYMENTS_OPEN] is false, selecting a paid plan never starts a payment.
 */
object ProUi {
    const val ENABLED = true

    /** Controls new YooKassa checkout. Legacy restoration uses the server allowlist. */
    const val PAYMENTS_OPEN = false

    /** The gate as screens apply it: every feature is open until plans are offered. */
    fun allows(
        state: EntitlementState,
        feature: ProFeature,
        offered: Boolean = ENABLED,
    ): Boolean = !offered || EntitlementPolicy.allows(state, feature)
}
