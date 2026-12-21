package com.plantdiseases.app.data.account

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

enum class AuthProvider(val wireName: String) {
    YANDEX("yandex"),
    VK("vk"),
    EMAIL("email"),
}

@Serializable
data class TokenProfile(
    val nickname: String,
    @SerialName("community_actor_id") val communityActorId: String,
)

@Serializable
data class AccountSession(
    @SerialName("session_id") val sessionId: String,
    @SerialName("installation_id") val installationId: String,
    @SerialName("device_label") val deviceLabel: String = GENERIC_DEVICE_LABEL,
    @SerialName("created_at") val createdAt: String,
    @SerialName("last_used_at") val lastUsedAt: String,
    @SerialName("idle_expires_at") val idleExpiresAt: String,
    @SerialName("absolute_expires_at") val absoluteExpiresAt: String,
    val current: Boolean,
) {
    companion object {
        const val GENERIC_DEVICE_LABEL = "Android device"
    }
}

@Serializable
data class AuthResponse(
    val status: String,
    @SerialName("access_token") val accessToken: String? = null,
    @SerialName("refresh_token") val refreshToken: String? = null,
    @SerialName("token_type") val tokenType: String? = null,
    @SerialName("expires_in") val expiresIn: Int = 0,
    val profile: TokenProfile? = null,
    val session: AccountSession? = null,
    val provider: String? = null,
    @SerialName("pending_signup_token") val pendingSignupToken: String? = null,
)

sealed interface ExchangeResult {
    data class Authenticated(
        val accessToken: String,
        val refreshToken: String,
        val expiresIn: Int,
        val profile: TokenProfile,
        val session: AccountSession,
    ) : ExchangeResult

    data class ProfileRequired(
        val provider: AuthProvider,
        val pendingSignupToken: String,
        val expiresIn: Int,
    ) : ExchangeResult
}

@Serializable
data class ProviderProfile(
    val provider: String,
    @SerialName("display_name") val displayName: String,
    @SerialName("avatar_url") val avatarUrl: String? = null,
    @SerialName("refreshed_at") val refreshedAt: String? = null,
)

@Serializable
data class LinkedProvider(
    val provider: String,
    @SerialName("refreshed_at") val refreshedAt: String,
)

@Serializable
data class AccountProfile(
    val nickname: String,
    @SerialName("community_actor_id") val communityActorId: String,
    @SerialName("primary_provider") val primaryProvider: ProviderProfile,
    @SerialName("linked_providers") val linkedProviders: List<LinkedProvider> = emptyList(),
    @SerialName("nickname_changed_at") val nicknameChangedAt: String? = null,
    @SerialName("created_at") val createdAt: String,
    @SerialName("updated_at") val updatedAt: String,
    val state: String,
)

/** Server-authoritative access state. The Android client deliberately keeps
 * this tolerant of additive fields while the billing backend is rolled out. */
@Serializable
data class EntitlementsResponse(
    val plan: String = "free",
    val status: String = "none",
    @SerialName("valid_until") val validUntil: String? = null,
    @SerialName("auto_renewing") val autoRenewing: Boolean = false,
    @SerialName("billing_available") val billingAvailable: Boolean = false,
    @SerialName("billing_external_id") val billingExternalId: String? = null,
    val products: List<String> = emptyList(),
    @SerialName("rustore_restore_products") val rustoreRestoreProducts: List<String>? = null,
    @SerialName("rustore_active") val rustoreActive: Boolean = false,
    @SerialName("quota_policy_version") val quotaPolicyVersion: String? = null,
    val quotas: List<EntitlementQuotaResponse> = emptyList(),
)

@Serializable
data class EntitlementQuotaResponse(
    val feature: String,
    @SerialName("daily_limit") val dailyLimit: Int,
    val remaining: Int? = null,
    @SerialName("reset_at") val resetAt: String? = null,
)

@Serializable
data class SessionsResponse(val sessions: List<AccountSession> = emptyList())

@Serializable
data class ReauthResponse(
    @SerialName("reauth_token") val reauthToken: String,
    val scope: String,
    @SerialName("expires_in") val expiresIn: Int,
)

@Serializable
data class LinkResponse(val status: String, val provider: String)

@Serializable
data class NicknameResponse(
    val nickname: String,
    @SerialName("access_token") val accessToken: String,
    @SerialName("token_type") val tokenType: String,
    @SerialName("expires_in") val expiresIn: Int,
)

@Serializable
data class DeletionResponse(val status: String)

@Serializable
data class EmailVerificationResponse(
    val status: String,
    val provider: String,
    @SerialName("pending_signup_token") val pendingSignupToken: String,
    @SerialName("expires_in") val expiresIn: Int,
)

@Serializable
data class EmailCodeSentResponse(
    val status: String,
    val provider: String,
    @SerialName("expires_in") val expiresIn: Int,
)

@Serializable
data class PasswordResetRequestedResponse(
    val status: String,
    @SerialName("expires_in") val expiresIn: Int,
    /** The code is bound to this token: only a confirm that sends it back can use the code. */
    @SerialName("reset_token") val resetToken: String? = null,
)

@Serializable
internal data class ExchangeRequest(
    @SerialName("provider_access_token") val providerAccessToken: String,
    @SerialName("installation_id") val installationId: String,
)

@Serializable
internal data class EmailCredentialRequest(
    val email: String,
    val password: String,
    @SerialName("installation_id") val installationId: String,
)

@Serializable
internal data class EmailVerifyRequest(
    @SerialName("pending_signup_token") val pendingSignupToken: String,
    val code: String,
    @SerialName("installation_id") val installationId: String,
)

@Serializable
internal data class PasswordResetRequest(
    val email: String,
    // Asks for a reset token, so nobody else's guesses or requests can void the mailed code.
    // No default: the account client does not encode default values.
    @SerialName("with_token") val withToken: Boolean,
)

@Serializable
internal data class PasswordResetConfirmRequest(
    val email: String,
    val code: String,
    @SerialName("new_password") val newPassword: String,
    @SerialName("reset_token") val resetToken: String? = null,
)

@Serializable
internal data class EmailAddRequest(
    val email: String,
    val password: String,
    @SerialName("reauth_token") val reauthToken: String,
)

@Serializable
internal data class EmailAddConfirmRequest(
    val code: String,
)

@Serializable
internal data class CompleteSignupRequest(
    @SerialName("pending_signup_token") val pendingSignupToken: String,
    @SerialName("completion_id") val completionId: String,
    val nickname: String,
    @SerialName("installation_id") val installationId: String,
)

@Serializable
internal data class CancelSignupRequest(
    @SerialName("pending_signup_token") val pendingSignupToken: String,
    @SerialName("completion_id") val completionId: String,
    @SerialName("installation_id") val installationId: String,
)

@Serializable
internal data class ConfirmSignupRequest(
    @SerialName("pending_signup_token") val pendingSignupToken: String,
    @SerialName("completion_id") val completionId: String,
    @SerialName("installation_id") val installationId: String,
)

@Serializable
internal data class RefreshRequest(
    @SerialName("refresh_token") val refreshToken: String,
    @SerialName("rotation_id") val rotationId: String,
)

@Serializable
internal data class LogoutRequest(@SerialName("refresh_token") val refreshToken: String)

@Serializable
internal data class ReauthRequest(
    val provider: String,
    @SerialName("provider_access_token") val providerAccessToken: String,
    val scope: String,
)

@Serializable
internal data class EmailReauthRequest(
    val password: String,
    val scope: String,
)

@Serializable
internal data class LinkRequest(
    @SerialName("provider_access_token") val providerAccessToken: String,
    @SerialName("reauth_token") val reauthToken: String,
)

@Serializable
internal data class NicknameRequest(val nickname: String)

@Serializable
internal data class DeletionRequest(@SerialName("reauth_token") val reauthToken: String)

@Serializable
internal data class YooKassaCheckoutRequest(
    val plan: String,
    val period: String,
    @SerialName("request_id") val requestId: String,
)

@Serializable
data class YooKassaCheckout(
    @SerialName("order_id") val orderId: String,
    val status: String,
    @SerialName("confirmation_url") val confirmationUrl: String? = null,
    @SerialName("request_id") val requestId: String? = null,
    val plan: String? = null,
    val period: String? = null,
    @SerialName("amount_minor") val amountMinor: Int? = null,
    val currency: String? = null,
)

@Serializable
internal data class RustoreVerificationRequest(
    @SerialName("product_id") val productId: String,
    @SerialName("purchase_id") val purchaseId: String,
    val sandbox: Boolean,
)

@Serializable
internal data class PushDeviceRequest(
    @SerialName("fcm_token") val fcmToken: String,
    val platform: String,
    // Tells the server this build handles the contentless wake-up
    // (PlantMessagingService). The server registers no build without it.
    val wakeups: Boolean,
)

@Serializable
internal data class ErrorEnvelope(val error: ErrorCode)

@Serializable
internal data class ErrorCode(val code: String)
