package com.plantdiseases.app.billing

import com.plantdiseases.app.data.account.EntitlementQuotaResponse
import java.time.Instant

/** The paid ladder. Order matters: a higher tier includes everything below it. */
enum class SubscriptionTier {
    FREE,
    PLUS,
    PRO,
    ;

    fun includes(other: SubscriptionTier): Boolean = ordinal >= other.ordinal

    companion object {
        fun fromPlan(plan: String?): SubscriptionTier = when (plan?.trim()?.lowercase()) {
            "pro" -> PRO
            "plus" -> PLUS
            else -> FREE
        }
    }
}

/** All paid-feature decisions go through this enum instead of screen-local booleans. */
enum class ProFeature(val wireName: String, val minimumTier: SubscriptionTier) {
    LUNAR_FULL_CALENDAR("lunar_full_calendar", SubscriptionTier.PLUS),
    LUNAR_GARDEN_AGGREGATE("lunar_garden_aggregate", SubscriptionTier.PLUS),
}

data class EntitlementSnapshot(
    val plan: String,
    val status: String,
    val validUntil: String?,
    val autoRenewing: Boolean,
    /** True only when the account backend can verify new RuStore purchases. */
    val billingAvailable: Boolean,
    val billingExternalId: String?,
    val products: List<String>,
    /** Version of the server-side quota policy that produced [quotas]. */
    val quotaPolicyVersion: String?,
    val quotas: Map<String, EntitlementQuotaResponse>,
    val rustoreRestoreProducts: List<String> = if (billingAvailable) products else emptyList(),
    val rustoreActive: Boolean = false,
) {
    companion object {
        val FREE = EntitlementSnapshot(
            plan = "free",
            status = "none",
            validUntil = null,
            autoRenewing = false,
            billingAvailable = false,
            billingExternalId = null,
            products = emptyList(),
            quotaPolicyVersion = null,
            quotas = emptyMap(),
        )
    }
}

sealed interface EntitlementState {
    data object Free : EntitlementState

    data class Checking(val previous: EntitlementSnapshot? = null) : EntitlementState

    data class Ready(val entitlement: EntitlementSnapshot) : EntitlementState

    /** Keeps a still-valid in-memory server result usable during a brief outage. */
    data class Unavailable(val lastKnown: EntitlementSnapshot? = null) : EntitlementState
}

object EntitlementPolicy {
    fun snapshot(state: EntitlementState): EntitlementSnapshot? = when (state) {
        EntitlementState.Free -> EntitlementSnapshot.FREE
        is EntitlementState.Checking -> state.previous
        is EntitlementState.Ready -> state.entitlement
        is EntitlementState.Unavailable -> state.lastKnown
    }

    fun allows(
        state: EntitlementState,
        feature: ProFeature,
        now: Instant = Instant.now(),
    ): Boolean = tier(state, now).includes(feature.minimumTier)

    /** The tier the server currently grants; anything unproven counts as FREE. */
    fun tier(state: EntitlementState, now: Instant = Instant.now()): SubscriptionTier =
        snapshot(state)?.activeTier(now) ?: SubscriptionTier.FREE

    fun isActivePro(state: EntitlementState, now: Instant = Instant.now()): Boolean =
        tier(state, now) == SubscriptionTier.PRO

    /** Plus or Pro, verified by the server and not yet expired. */
    fun isActivePaid(state: EntitlementState, now: Instant = Instant.now()): Boolean =
        tier(state, now) != SubscriptionTier.FREE

    /**
     * Charging and restoration require stronger evidence than feature access:
     * only a fresh Ready response may be used, never a cached outage snapshot.
     */
    fun billingSnapshotOrNull(state: EntitlementState): EntitlementSnapshot? =
        (state as? EntitlementState.Ready)?.entitlement?.takeIf { entitlement ->
            entitlement.billingAvailable &&
                !entitlement.billingExternalId.isNullOrBlank() &&
                entitlement.products.isNotEmpty()
        }

    fun rustoreRestoreSnapshotOrNull(state: EntitlementState): EntitlementSnapshot? =
        (state as? EntitlementState.Ready)?.entitlement?.takeIf { entitlement ->
            !entitlement.billingExternalId.isNullOrBlank() && entitlement.rustoreRestoreProducts.isNotEmpty()
        }

    private fun EntitlementSnapshot.activeTier(now: Instant): SubscriptionTier {
        val planTier = SubscriptionTier.fromPlan(plan)
        val active = planTier != SubscriptionTier.FREE &&
            status.lowercase() in ACTIVE_STATUSES &&
            isWithinValidity(now)
        return if (active) planTier else SubscriptionTier.FREE
    }

    private fun EntitlementSnapshot.isWithinValidity(now: Instant): Boolean {
        // The backend always returns an expiry for an active/trial/grace paid
        // grant. A missing or malformed value is not proof of paid access.
        val rawExpiry = validUntil ?: return false
        val expiry = runCatching { Instant.parse(rawExpiry) }.getOrNull() ?: return false
        return expiry.isAfter(now)
    }

    private val ACTIVE_STATUSES = setOf("active", "trial", "grace")
}
