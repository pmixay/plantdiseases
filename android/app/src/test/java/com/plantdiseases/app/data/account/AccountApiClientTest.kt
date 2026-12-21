package com.plantdiseases.app.data.account

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.testutil.FakeAccountApi
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Before
import org.junit.Test

class AccountApiClientTest {
    private lateinit var server: MockWebServer
    private lateinit var api: AccountApiClient

    @Before
    fun setup() {
        server = MockWebServer()
        server.start()
        api = AccountApiClient(server.url("/id/").toString())
    }

    @After
    fun teardown() {
        server.shutdown()
    }

    @Test
    fun exchangeSendsNoBearerOrHardware_andParsesProfileRequired() = runBlocking {
        server.enqueue(
            jsonResponse(
                """
                {
                    "status":"profile_required",
                    "provider":"yandex",
                    "pending_signup_token":"pending",
                    "expires_in":600
                }
                """.trimIndent(),
            ),
        )

        val result = api.exchange(AuthProvider.YANDEX, "synthetic-token", FakeAccountApi.INSTALLATION_ID)

        assertThat(result).isInstanceOf(ExchangeResult.ProfileRequired::class.java)
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/yandex/exchange")
        assertThat(request.getHeader("Authorization")).isNull()
        assertThat(request.getHeader("User-Agent")).isEqualTo("PlantDiseases-Android")
        val body = request.body.readUtf8()
        assertThat(body).contains("synthetic-token")
        assertThat(body).contains(FakeAccountApi.INSTALLATION_ID)
        assertThat(body.lowercase()).doesNotContain("model")
        assertThat(body.lowercase()).doesNotContain("manufacturer")
    }

    @Test
    fun emailRegistrationUsesDedicatedEndpoint_andParsesVerificationRequired() = runBlocking {
        server.enqueue(
            jsonResponse(
                """
                {
                    "status":"verification_required",
                    "provider":"email",
                    "pending_signup_token":"email-pending",
                    "expires_in":900
                }
                """.trimIndent(),
            ),
        )

        val result = api.registerEmail(
            "gardener@example.com",
            "correct horse garden staple",
            FakeAccountApi.INSTALLATION_ID,
        )

        assertThat(result.status).isEqualTo("verification_required")
        assertThat(result.provider).isEqualTo("email")
        assertThat(result.pendingSignupToken).isEqualTo("email-pending")
        assertThat(result.expiresIn).isEqualTo(900)
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/email/register")
        assertThat(request.getHeader("Authorization")).isNull()
        assertThat(request.body.readUtf8()).isEqualTo(
            """{"email":"gardener@example.com","password":"correct horse garden staple","installation_id":"${FakeAccountApi.INSTALLATION_ID}"}""",
        )
    }

    @Test
    fun emailVerificationPostsCodeAndParsesProfileRequired() = runBlocking {
        server.enqueue(
            jsonResponse(
                """
                {
                    "status":"profile_required",
                    "provider":"email",
                    "pending_signup_token":"email-verified-pending",
                    "expires_in":600
                }
                """.trimIndent(),
            ),
        )

        val result = api.verifyEmail(
            "email-pending",
            "123456",
            FakeAccountApi.INSTALLATION_ID,
        )

        assertThat(result.provider).isEqualTo(AuthProvider.EMAIL)
        assertThat(result.pendingSignupToken).isEqualTo("email-verified-pending")
        assertThat(result.expiresIn).isEqualTo(600)
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/email/verify")
        assertThat(request.getHeader("Authorization")).isNull()
        assertThat(request.body.readUtf8()).isEqualTo(
            """{"pending_signup_token":"email-pending","code":"123456","installation_id":"${FakeAccountApi.INSTALLATION_ID}"}""",
        )
    }

    @Test
    fun emailVerificationRejectsAuthenticatedResponseShape() = runBlocking {
        server.enqueue(jsonResponse(authResponseBody("authenticated")))

        val failure = runCatching {
            api.verifyEmail("email-pending", "123456", FakeAccountApi.INSTALLATION_ID)
        }.exceptionOrNull()

        assertThat(failure).isInstanceOf(AccountApiException::class.java)
        assertThat((failure as AccountApiException).errorCode)
            .isEqualTo("invalid_email_verification_response")
    }

    @Test
    fun emailLoginCanReturnAuthenticatedSessionWithoutProviderBearer() = runBlocking {
        server.enqueue(jsonResponse(authResponseBody("authenticated")))

        val result = api.loginEmail(
            "gardener@example.com",
            "correct horse garden staple",
            FakeAccountApi.INSTALLATION_ID,
        )

        assertThat(result).isInstanceOf(ExchangeResult.Authenticated::class.java)
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/email/login")
        assertThat(request.getHeader("Authorization")).isNull()
    }

    @Test
    fun passwordResetRequestAndConfirmUseDedicatedEndpoints() = runBlocking {
        server.enqueue(
            MockResponse()
                .setResponseCode(202)
                .setHeader("Content-Type", "application/json")
                .setBody(
                    """{"status":"code_sent_if_registered","expires_in":900,"reset_token":"tok-1"}""",
                ),
        )
        server.enqueue(MockResponse().setResponseCode(204))

        val requested = api.requestPasswordReset("gardener@example.com")
        api.confirmPasswordReset(
            "gardener@example.com",
            "654321",
            "brand new garden passphrase",
            requested.resetToken,
        )

        assertThat(requested.status).isEqualTo("code_sent_if_registered")
        assertThat(requested.expiresIn).isEqualTo(900)
        assertThat(requested.resetToken).isEqualTo("tok-1")
        val requestCall = server.takeRequest()
        assertThat(requestCall.path).isEqualTo("/id/v1/auth/email/password-reset/request")
        assertThat(requestCall.getHeader("Authorization")).isNull()
        assertThat(requestCall.body.readUtf8())
            .isEqualTo("""{"email":"gardener@example.com","with_token":true}""")

        val confirmCall = server.takeRequest()
        assertThat(confirmCall.path).isEqualTo("/id/v1/auth/email/password-reset/confirm")
        assertThat(confirmCall.getHeader("Authorization")).isNull()
        assertThat(confirmCall.body.readUtf8()).isEqualTo(
            """{"email":"gardener@example.com","code":"654321",""" +
                """"new_password":"brand new garden passphrase","reset_token":"tok-1"}""",
        )
    }

    @Test
    fun addEmailAndConfirmCarryAccountBearer() = runBlocking {
        server.enqueue(
            MockResponse()
                .setResponseCode(202)
                .setHeader("Content-Type", "application/json")
                .setBody("""{"status":"verification_required","provider":"email","expires_in":900}"""),
        )
        server.enqueue(jsonResponse("""{"status":"linked","provider":"email"}"""))

        val codeSent = api.addEmail(
            "account-access-token",
            "gardener@example.com",
            "correct horse garden staple",
            "reauth-link-email",
        )
        val linked = api.confirmAddEmail("account-access-token", "112233")

        assertThat(codeSent.status).isEqualTo("verification_required")
        assertThat(codeSent.expiresIn).isEqualTo(900)
        assertThat(linked.status).isEqualTo("linked")
        assertThat(linked.provider).isEqualTo("email")

        val addCall = server.takeRequest()
        assertThat(addCall.path).isEqualTo("/id/v1/auth/email/add")
        assertThat(addCall.getHeader("Authorization")).isEqualTo("Bearer account-access-token")
        assertThat(addCall.body.readUtf8()).isEqualTo(
            """{"email":"gardener@example.com","password":"correct horse garden staple","reauth_token":"reauth-link-email"}""",
        )

        val confirmCall = server.takeRequest()
        assertThat(confirmCall.path).isEqualTo("/id/v1/auth/email/add/confirm")
        assertThat(confirmCall.getHeader("Authorization")).isEqualTo("Bearer account-access-token")
        assertThat(confirmCall.body.readUtf8()).isEqualTo("""{"code":"112233"}""")
    }

    @Test
    fun emailReauthenticationCarriesAccountBearerToDedicatedEndpoint() = runBlocking {
        server.enqueue(
            jsonResponse(
                """
                {
                    "reauth_token":"reauth-proof",
                    "scope":"link_yandex",
                    "expires_in":300
                }
                """.trimIndent(),
            ),
        )

        val result = api.reauthenticateEmail(
            "account-access-token",
            "correct horse garden staple",
            "link_yandex",
        )

        assertThat(result.reauthToken).isEqualTo("reauth-proof")
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/email/reauth")
        assertThat(request.getHeader("Authorization")).isEqualTo("Bearer account-access-token")
        assertThat(request.body.readUtf8()).isEqualTo(
            """{"password":"correct horse garden staple","scope":"link_yandex"}""",
        )
    }

    @Test
    fun emailRegistrationRejectsAnAuthenticatedResponseShape() = runBlocking {
        server.enqueue(jsonResponse(authResponseBody("authenticated")))

        val failure = runCatching {
            api.registerEmail(
                "gardener@example.com",
                "correct horse garden staple",
                FakeAccountApi.INSTALLATION_ID,
            )
        }.exceptionOrNull()

        assertThat(failure).isInstanceOf(AccountApiException::class.java)
        assertThat((failure as AccountApiException).errorCode)
            .isEqualTo("invalid_email_registration_response")
    }

    @Test
    fun protectedProfileRequestCarriesBearerOnlyToAccountOrigin() = runBlocking {
        server.enqueue(
            jsonResponse(
                """
                {
                    "nickname":"Beta",
                    "community_actor_id":"${FakeAccountApi.ACTOR_ID}",
                    "primary_provider":{
                        "provider":"vk",
                        "display_name":"Synthetic VK",
                        "avatar_url":null,
                        "refreshed_at":null
                    },
                    "linked_providers":[],
                    "nickname_changed_at":null,
                    "created_at":"2026-01-01T00:00:00Z",
                    "updated_at":"2026-01-01T00:00:00Z",
                    "state":"active"
                }
                """.trimIndent(),
            ),
        )

        val profile = api.me("account-access-token")

        assertThat(profile.nickname).isEqualTo("Beta")
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/me")
        assertThat(request.getHeader("Authorization")).isEqualTo("Bearer account-access-token")
    }

    @Test
    fun entitlementsDecodeVersionedQuotaPolicy() = runBlocking {
        server.enqueue(
            jsonResponse(
                """
                {
                    "plan":"free",
                    "status":"none",
                    "valid_until":null,
                    "auto_renewing":false,
                    "billing_available":false,
                    "billing_external_id":"${FakeAccountApi.ACTOR_ID}",
                    "products":[],
                    "quota_policy_version":"launch-2026-08-v1",
                    "quotas":[{
                        "feature":"gamma_analysis",
                        "daily_limit":5,
                        "remaining":3,
                        "reset_at":"2026-08-27T00:00:00Z"
                    }]
                }
                """.trimIndent(),
            ),
        )

        val result = api.entitlements("account-access-token")

        assertThat(result.quotaPolicyVersion).isEqualTo("launch-2026-08-v1")
        assertThat(result.quotas.single().dailyLimit).isEqualTo(5)
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/entitlements")
        assertThat(request.getHeader("Authorization")).isEqualTo("Bearer account-access-token")
    }

    @Test
    fun stableErrorCodeIsPreserved() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(401)
                .setHeader("Content-Type", "application/json")
                .setBody("""{"error":{"code":"refresh_expired"}}"""),
        )

        val failure = runCatching {
            api.refresh("expired-refresh", "00000000-0000-4000-8000-000000000010")
        }.exceptionOrNull()

        assertThat(failure).isInstanceOf(AccountApiException::class.java)
        assertThat((failure as AccountApiException).statusCode).isEqualTo(401)
        assertThat(failure.errorCode).isEqualTo("refresh_expired")
        val request = server.takeRequest()
        assertThat(request.getHeader("Authorization")).isNull()
        assertThat(request.body.readUtf8()).isEqualTo(
            """{"refresh_token":"expired-refresh","rotation_id":"00000000-0000-4000-8000-000000000010"}""",
        )
    }

    @Test
    fun logoutUsesRefreshProofWithoutBearerHeader() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(204))

        api.logout("refresh-proof")

        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/logout")
        assertThat(request.getHeader("Authorization")).isNull()
        assertThat(request.body.readUtf8()).isEqualTo("{\"refresh_token\":\"refresh-proof\"}")
    }

    @Test
    fun credentialedRedirectIsRejectedWithoutContactingRedirectOrigin() = runBlocking {
        val redirectOrigin = MockWebServer()
        redirectOrigin.start()
        try {
            server.enqueue(
                MockResponse()
                    .setResponseCode(307)
                    .setHeader("Location", redirectOrigin.url("/collect")),
            )

            val failure = runCatching { api.logout("must-not-leave-account-origin") }
                .exceptionOrNull()

            assertThat(failure).isInstanceOf(AccountApiException::class.java)
            assertThat(server.requestCount).isEqualTo(1)
            assertThat(redirectOrigin.requestCount).isEqualTo(0)
        } finally {
            redirectOrigin.shutdown()
        }
    }

    @Test
    fun oneUseAccountMutationIsNotAutomaticallyRetriedOn503() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(503)
                .setHeader("Content-Type", "application/json")
                .setBody("""{"error":{"code":"temporarily_unavailable"}}"""),
        )
        server.enqueue(jsonResponse("""{"status":"authenticated"}"""))

        val failure = runCatching {
            api.completeSignup(
                "one-use-pending",
                "00000000-0000-4000-8000-000000000011",
                "Beta Gardener",
                FakeAccountApi.INSTALLATION_ID,
            )
        }.exceptionOrNull()

        assertThat(failure).isInstanceOf(AccountApiException::class.java)
        assertThat(server.requestCount).isEqualTo(1)
    }

    @Test
    fun signupCompletionCarriesTheSameLogicalIdentityThroughCompleteAndConfirm() = runBlocking {
        val completionId = "00000000-0000-4000-8000-000000000011"
        server.enqueue(
            jsonResponse(
                """
                {
                    "status":"confirmation_required",
                    "access_token":"access",
                    "refresh_token":"refresh",
                    "token_type":"Bearer",
                    "expires_in":900,
                    "profile":{
                        "nickname":"Beta Gardener",
                        "community_actor_id":"${FakeAccountApi.ACTOR_ID}"
                    },
                    "session":{
                        "session_id":"${FakeAccountApi.SESSION_ID}",
                        "installation_id":"${FakeAccountApi.INSTALLATION_ID}",
                        "device_label":"Android device",
                        "created_at":"2026-01-01T00:00:00Z",
                        "last_used_at":"2026-01-01T00:00:00Z",
                        "idle_expires_at":"2026-02-01T00:00:00Z",
                        "absolute_expires_at":"2026-03-01T00:00:00Z",
                        "current":true
                    }
                }
                """.trimIndent(),
            ),
        )
        server.enqueue(MockResponse().setResponseCode(204))

        api.completeSignup(
            "pending-proof",
            completionId,
            "Beta Gardener",
            FakeAccountApi.INSTALLATION_ID,
        )
        api.confirmSignup(
            "pending-proof",
            completionId,
            FakeAccountApi.INSTALLATION_ID,
        )

        val complete = server.takeRequest()
        assertThat(complete.path).isEqualTo("/id/v1/auth/signup/complete")
        assertThat(complete.body.readUtf8()).isEqualTo(
            """{"pending_signup_token":"pending-proof","completion_id":"$completionId","nickname":"Beta Gardener","installation_id":"${FakeAccountApi.INSTALLATION_ID}"}""",
        )
        val confirm = server.takeRequest()
        assertThat(confirm.path).isEqualTo("/id/v1/auth/signup/confirm")
        assertThat(confirm.body.readUtf8()).isEqualTo(
            """{"pending_signup_token":"pending-proof","completion_id":"$completionId","installation_id":"${FakeAccountApi.INSTALLATION_ID}"}""",
        )
    }

    @Test
    fun authResponseStatusCannotBeConfusedAcrossEndpoints() = runBlocking {
        val completionId = "00000000-0000-4000-8000-000000000011"
        server.enqueue(jsonResponse(authResponseBody("confirmation_required")))
        val exchangeFailure = runCatching {
            api.exchange(
                AuthProvider.YANDEX,
                "provider-proof",
                FakeAccountApi.INSTALLATION_ID,
            )
        }.exceptionOrNull()

        server.enqueue(jsonResponse(authResponseBody("authenticated")))
        val completionFailure = runCatching {
            api.completeSignup(
                "pending-proof",
                completionId,
                "Beta Gardener",
                FakeAccountApi.INSTALLATION_ID,
            )
        }.exceptionOrNull()

        server.enqueue(jsonResponse(authResponseBody("confirmation_required")))
        val refreshFailure = runCatching {
            api.refresh("refresh", completionId)
        }.exceptionOrNull()

        assertThat((exchangeFailure as AccountApiException).errorCode)
            .isEqualTo("invalid_auth_response")
        assertThat((completionFailure as AccountApiException).errorCode)
            .isEqualTo("invalid_signup_completion_response")
        assertThat((refreshFailure as AccountApiException).errorCode)
            .isEqualTo("invalid_auth_response")
    }

    @Test
    fun oneUseAccountMutationDisablesOkHttpConnectionRetries() {
        val field = AccountApiClient::class.java.getDeclaredField("okHttp")
            .apply { isAccessible = true }
        val transport = field.get(api) as OkHttpClient

        assertThat(transport.retryOnConnectionFailure).isFalse()
    }

    @Test
    fun credentialRequestIsNeverFollowedToRedirectTarget() = runBlocking {
        val redirectTarget = MockWebServer()
        redirectTarget.start()
        try {
            redirectTarget.enqueue(
                jsonResponse(
                    """{"status":"authenticated","access_token":"escaped","refresh_token":"escaped"}""",
                ),
            )
            server.enqueue(
                MockResponse().setResponseCode(307)
                    .setHeader("Location", redirectTarget.url("/capture")),
            )

            val failure = runCatching {
                api.refresh(
                    "private-refresh-token",
                    "00000000-0000-4000-8000-000000000012",
                )
            }.exceptionOrNull()

            assertThat(failure).isInstanceOf(AccountApiException::class.java)
            assertThat((failure as AccountApiException).statusCode).isEqualTo(307)
            assertThat(server.requestCount).isEqualTo(1)
            assertThat(redirectTarget.requestCount).isEqualTo(0)
        } finally {
            redirectTarget.shutdown()
        }
    }

    @Test
    fun pushRegistrationIsPrivateAndContainsNoHardwareFields() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(204))

        api.registerPush("account-access-token", "synthetic-fcm-token")

        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/push/device")
        assertThat(request.getHeader("Authorization")).isEqualTo("Bearer account-access-token")
        val body = request.body.readUtf8()
        assertThat(body).contains("\"fcm_token\":\"synthetic-fcm-token\"")
        assertThat(body).contains("\"platform\":\"android\"")
        // Without this the server does not register the device (older builds).
        assertThat(body).contains("\"wakeups\":true")
        for (forbidden in listOf("model", "manufacturer", "brand", "device", "product")) {
            assertThat(body.lowercase()).doesNotContain("\"$forbidden\"")
        }
    }

    private fun jsonResponse(body: String): MockResponse = MockResponse()
        .setResponseCode(200)
        .setHeader("Content-Type", "application/json")
        .setBody(body)

    private fun authResponseBody(status: String) =
        """
        {
            "status":"$status",
            "access_token":"access",
            "refresh_token":"refresh",
            "token_type":"Bearer",
            "expires_in":900,
            "profile":{
                "nickname":"Beta Gardener",
                "community_actor_id":"${FakeAccountApi.ACTOR_ID}"
            },
            "session":{
                "session_id":"${FakeAccountApi.SESSION_ID}",
                "installation_id":"${FakeAccountApi.INSTALLATION_ID}",
                "device_label":"Android device",
                "created_at":"2026-01-01T00:00:00Z",
                "last_used_at":"2026-01-01T00:00:00Z",
                "idle_expires_at":"2026-02-01T00:00:00Z",
                "absolute_expires_at":"2026-03-01T00:00:00Z",
                "current":true
            }
        }
        """.trimIndent()
}
