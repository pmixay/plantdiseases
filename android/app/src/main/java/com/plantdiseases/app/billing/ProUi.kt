package com.plantdiseases.app.billing

/**
 * The existing plan gates and catalog preview can run independently of checkout.
 * While [PAYMENTS_OPEN] is false, selecting a paid plan never starts a payment.
 */
object ProUi {
    /**
     * Whether Plus and Pro are on screen at all: the profile's plans card, the plans
     * screen, the lunar calendar's lock and plan wording in the limit dialogs. Off in
     * 2.0 (plans come back in 2.1): limit dialogs then only say that signing in gives a
     * bigger daily allowance, and nothing is locked behind a plan.
     */
    const val ENABLED = false

    /** Controls new YooKassa checkout. Legacy restoration uses the server allowlist. */
    const val PAYMENTS_OPEN = false

    /** The gate as screens apply it: every feature is open until plans are offered. */
    fun allows(
        state: EntitlementState,
        feature: ProFeature,
        offered: Boolean = ENABLED,
    ): Boolean = !offered || EntitlementPolicy.allows(state, feature)
}
