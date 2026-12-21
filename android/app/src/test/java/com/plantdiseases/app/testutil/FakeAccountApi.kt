package com.plantdiseases.app.testutil

import com.plantdiseases.app.data.account.AccountApi
import com.plantdiseases.app.data.account.AccountProfile
import com.plantdiseases.app.data.account.AccountSession
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.data.account.DeletionResponse
import com.plantdiseases.app.data.account.EmailCodeSentResponse
import com.plantdiseases.app.data.account.EmailVerificationResponse
import com.plantdiseases.app.data.account.EntitlementsResponse
import com.plantdiseases.app.data.account.ExchangeResult
import com.plantdiseases.app.data.account.LinkResponse
import com.plantdiseases.app.data.account.NicknameResponse
import com.plantdiseases.app.data.account.PasswordResetRequestedResponse
import com.plantdiseases.app.data.account.ReauthResponse
import com.plantdiseases.app.data.account.TokenProfile
import com.plantdiseases.app.data.account.YooKassaCheckout

open class FakeAccountApi : AccountApi {
    var exchangeResult: ExchangeResult = authenticated()
    var exchangeCalls = 0
    var lastExchangeInstallationId: String? = null
    var emailRegistrationResult = emailVerificationRequired()
    var emailVerifyResult = emailProfileRequired()
    var emailLoginResult: ExchangeResult = authenticated()
    var emailPasswordResetRequestResult = PasswordResetRequestedResponse(
        status = "code_sent_if_registered",
        expiresIn = 900,
    )
    var addEmailResult = EmailCodeSentResponse(
        status = "verification_required",
        provider = AuthProvider.EMAIL.wireName,
        expiresIn = 900,
    )
    var confirmAddEmailResult = LinkResponse("linked", AuthProvider.EMAIL.wireName)
    var emailRegistrationCalls = 0
    var emailVerifyCalls = 0
    var emailLoginCalls = 0
    var passwordResetRequestCalls = 0
    var passwordResetConfirmCalls = 0
    var addEmailCalls = 0
    var confirmAddEmailCalls = 0
    var lastEmail: String? = null
    var lastEmailPassword: String? = null
    var lastEmailInstallationId: String? = null
    var lastVerifyToken: String? = null
    var lastVerifyCode: String? = null
    var lastPasswordResetEmail: String? = null
    var lastPasswordResetCode: String? = null
    var lastPasswordResetNewPassword: String? = null
    var lastPasswordResetToken: String? = null
    var lastAddEmailReauthToken: String? = null
    var lastAddEmailCode: String? = null
    var emailRegistrationFailure: Exception? = null
    var emailVerifyFailure: Exception? = null
    var emailLoginFailure: Exception? = null
    var passwordResetRequestFailure: Exception? = null
    var passwordResetConfirmFailure: Exception? = null
    var addEmailFailure: Exception? = null
    var confirmAddEmailFailure: Exception? = null
    var emailReauthCalls = 0
    var lastEmailReauthPassword: String? = null
    var lastEmailReauthScope: String? = null
    var refreshResult: ExchangeResult.Authenticated = authenticated()
    var completeResult: ExchangeResult.Authenticated = authenticated()
    var completeCalls = 0
    var confirmCalls = 0
    var refreshCalls = 0
    var lastRefreshRotationId: String? = null
    var logoutCalls = 0
    var revokeSessionCalls = 0
    var registerPushCalls = 0
    var disablePushCalls = 0
    var lastPushToken: String? = null
    var lastLogoutRefreshToken: String? = null
    var lastRevokedAccessToken: String? = null
    var lastRevokedSessionId: String? = null
    val logoutRefreshTokens = mutableListOf<String>()
    var cancelCalls = 0
    var lastCompletionId: String? = null
    var lastCompletionInstallationId: String? = null
    var lastCompletionNickname: String? = null
    var logoutFailure: Exception? = null
    var revokeSessionFailure: Exception? = null
    var onRefresh: suspend () -> Unit = {}
    var onComplete: suspend () -> Unit = {}
    var onConfirm: suspend () -> Unit = {}
    var onCancel: suspend () -> Unit = {}
    var onLogout: suspend () -> Unit = {}
    var onRegisterPush: suspend () -> Unit = {}
    var onDisablePush: suspend () -> Unit = {}

    override suspend fun exchange(
        provider: AuthProvider,
        providerAccessToken: String,
        installationId: String,
    ): ExchangeResult {
        exchangeCalls++
        lastExchangeInstallationId = installationId
        return exchangeResult
    }

    override suspend fun registerEmail(
        email: String,
        password: String,
        installationId: String,
    ): EmailVerificationResponse {
        emailRegistrationCalls++
        lastEmail = email
        lastEmailPassword = password
        lastEmailInstallationId = installationId
        emailRegistrationFailure?.let { throw it }
        return emailRegistrationResult
    }

    override suspend fun verifyEmail(
        pendingSignupToken: String,
        code: String,
        installationId: String,
    ): ExchangeResult.ProfileRequired {
        emailVerifyCalls++
        lastVerifyToken = pendingSignupToken
        lastVerifyCode = code
        lastEmailInstallationId = installationId
        emailVerifyFailure?.let { throw it }
        return emailVerifyResult
    }

    override suspend fun loginEmail(
        email: String,
        password: String,
        installationId: String,
    ): ExchangeResult {
        emailLoginCalls++
        lastEmail = email
        lastEmailPassword = password
        lastEmailInstallationId = installationId
        emailLoginFailure?.let { throw it }
        return emailLoginResult
    }

    override suspend fun requestPasswordReset(email: String): PasswordResetRequestedResponse {
        passwordResetRequestCalls++
        lastPasswordResetEmail = email
        passwordResetRequestFailure?.let { throw it }
        return emailPasswordResetRequestResult
    }

    override suspend fun confirmPasswordReset(
        email: String,
        code: String,
        newPassword: String,
        resetToken: String?,
    ) {
        passwordResetConfirmCalls++
        lastPasswordResetEmail = email
        lastPasswordResetCode = code
        lastPasswordResetNewPassword = newPassword
        lastPasswordResetToken = resetToken
        passwordResetConfirmFailure?.let { throw it }
    }

    override suspend fun addEmail(
        accessToken: String,
        email: String,
        password: String,
        reauthToken: String,
    ): EmailCodeSentResponse {
        addEmailCalls++
        lastEmail = email
        lastEmailPassword = password
        lastAddEmailReauthToken = reauthToken
        addEmailFailure?.let { throw it }
        return addEmailResult
    }

    override suspend fun confirmAddEmail(
        accessToken: String,
        code: String,
    ): LinkResponse {
        confirmAddEmailCalls++
        lastAddEmailCode = code
        confirmAddEmailFailure?.let { throw it }
        return confirmAddEmailResult
    }

    override suspend fun completeSignup(
        pendingSignupToken: String,
        completionId: String,
        nickname: String,
        installationId: String,
    ): ExchangeResult.Authenticated {
        completeCalls++
        lastCompletionId = completionId
        lastCompletionInstallationId = installationId
        lastCompletionNickname = nickname
        onComplete()
        return completeResult.copy(profile = profile(nickname))
    }

    override suspend fun confirmSignup(
        pendingSignupToken: String,
        completionId: String,
        installationId: String,
    ) {
        confirmCalls++
        lastCompletionId = completionId
        lastCompletionInstallationId = installationId
        onConfirm()
    }

    override suspend fun cancelSignup(
        pendingSignupToken: String,
        completionId: String,
        installationId: String,
    ) {
        cancelCalls++
        lastCompletionId = completionId
        lastCompletionInstallationId = installationId
        onCancel()
    }

    override suspend fun refresh(
        refreshToken: String,
        rotationId: String,
    ): ExchangeResult.Authenticated {
        refreshCalls++
        lastRefreshRotationId = rotationId
        onRefresh()
        return refreshResult
    }

    override suspend fun logout(refreshToken: String) {
        logoutCalls++
        lastLogoutRefreshToken = refreshToken
        logoutRefreshTokens += refreshToken
        onLogout()
        logoutFailure?.let { throw it }
    }

    override suspend fun sessions(accessToken: String): List<AccountSession> = listOf(session())

    override suspend fun revokeSession(accessToken: String, sessionId: String) {
        revokeSessionCalls++
        lastRevokedAccessToken = accessToken
        lastRevokedSessionId = sessionId
        revokeSessionFailure?.let { throw it }
    }

    override suspend fun reauthenticate(
        accessToken: String,
        provider: AuthProvider,
        providerAccessToken: String,
        scope: String,
    ): ReauthResponse = ReauthResponse("reauth", scope, 300)

    override suspend fun reauthenticateEmail(
        accessToken: String,
        password: String,
        scope: String,
    ): ReauthResponse {
        emailReauthCalls++
        lastEmailReauthPassword = password
        lastEmailReauthScope = scope
        return ReauthResponse("email-reauth", scope, 300)
    }

    override suspend fun linkProvider(
        accessToken: String,
        provider: AuthProvider,
        providerAccessToken: String,
        reauthToken: String,
    ): LinkResponse = LinkResponse("linked", provider.wireName)

    override suspend fun me(accessToken: String): AccountProfile = error("not used")

    override suspend fun entitlements(accessToken: String): EntitlementsResponse =
        EntitlementsResponse()

    override suspend fun currentYooKassaCheckout(accessToken: String): YooKassaCheckout? = null

    override suspend fun startYooKassaCheckout(
        accessToken: String,
        plan: String,
        period: String,
        requestId: String,
    ): YooKassaCheckout = error("Unexpected checkout")

    override suspend fun yooKassaCheckoutStatus(
        accessToken: String,
        orderId: String,
    ): YooKassaCheckout = error("Unexpected checkout status")

    override suspend fun verifyRustorePurchase(
        accessToken: String,
        productId: String,
        purchaseId: String,
        sandbox: Boolean,
    ): EntitlementsResponse = EntitlementsResponse()

    override suspend fun changeNickname(accessToken: String, nickname: String): NicknameResponse =
        NicknameResponse(nickname, "new-access", "Bearer", 300)

    override suspend fun deleteAccount(
        accessToken: String,
        reauthToken: String,
    ): DeletionResponse = DeletionResponse("deletion_pending")

    override suspend fun registerPush(accessToken: String, fcmToken: String) {
        registerPushCalls++
        lastPushToken = fcmToken
        onRegisterPush()
    }

    override suspend fun disablePush(accessToken: String) {
        disablePushCalls++
        onDisablePush()
    }

    companion object {
        fun profile(nickname: String = "Beta Gardener") = TokenProfile(nickname, ACTOR_ID)

        fun session() = AccountSession(
            sessionId = SESSION_ID,
            installationId = INSTALLATION_ID,
            createdAt = "2026-01-01T00:00:00Z",
            lastUsedAt = "2026-01-01T00:00:00Z",
            idleExpiresAt = "2026-02-01T00:00:00Z",
            absoluteExpiresAt = "2026-03-01T00:00:00Z",
            current = true,
        )

        fun authenticated(
            accessToken: String = "access-1",
            refreshToken: String = "refresh-1",
            profile: TokenProfile = profile(),
            session: AccountSession = session(),
        ) = ExchangeResult.Authenticated(
            accessToken = accessToken,
            refreshToken = refreshToken,
            expiresIn = 300,
            profile = profile,
            session = session,
        )

        fun emailVerificationRequired() = EmailVerificationResponse(
            status = "verification_required",
            provider = AuthProvider.EMAIL.wireName,
            pendingSignupToken = "email-pending",
            expiresIn = 900,
        )

        fun emailProfileRequired() = ExchangeResult.ProfileRequired(
            provider = AuthProvider.EMAIL,
            pendingSignupToken = "email-pending",
            expiresIn = 600,
        )

        const val INSTALLATION_ID = "00000000-0000-4000-8000-000000000001"
        const val SESSION_ID = "00000000-0000-4000-8000-000000000002"
        const val ACTOR_ID = "00000000-0000-4000-8000-000000000003"
    }
}
