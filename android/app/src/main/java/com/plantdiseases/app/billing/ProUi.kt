package com.plantdiseases.app.billing

/**
 * Plus and Pro are on screen: the plans, the locked lunar calendar and the
 * limit dialogs offer them. They cannot be bought yet. While [PAYMENTS_OPEN]
 * is false no price is fetched and no payment sheet opens: a guest who taps a
 * plan is asked to sign in, a member is told payments are not open yet. Flip
 * [PAYMENTS_OPEN] once RuStore billing is live on the account service.
 * [ENABLED] false hides all of it again.
 */
object ProUi {
    const val ENABLED = true

    /** Whether a plan can actually be bought: RuStore prices and the pay sheet. */
    const val PAYMENTS_OPEN = false

    /** The gate as screens apply it: every feature is open until plans are offered. */
    fun allows(
        state: EntitlementState,
        feature: ProFeature,
        offered: Boolean = ENABLED,
    ): Boolean = !offered || EntitlementPolicy.allows(state, feature)
}
