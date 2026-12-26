package com.plantdiseases.app.data.remote

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.BuildConfig
import com.plantdiseases.app.data.account.AccountApiClient
import com.plantdiseases.app.data.model.UsageAquaDay
import com.plantdiseases.app.data.model.UsageDailyRequest
import com.plantdiseases.app.testutil.FakeAccountApi
import com.plantdiseases.app.util.AppVersionHeader
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Before
import org.junit.Test

/**
 * The app-API side of the anonymous usage metrics (server:
 * usage_metrics.py and routes_meta.py) against a real [MockWebServer]: the X-App-Version header
 * on every app API request and never on account-service requests, and the
 * anonymous POST /api/usage/daily.
 */
class UsageDailyApiNetworkTest {

    private lateinit var server: MockWebServer
    private lateinit var client: PlantApiClient
    private lateinit var api: PlantApiUsageDailyApi

    @Before
    fun setup() {
        server = MockWebServer()
        server.start()
        client = PlantApiClient(
            server.url("/").toString(),
            retryInterceptor = RetryInterceptor(maxRetries = 3, initialDelayMs = 1000, sleeper = {}),
        )
        api = PlantApiUsageDailyApi(client)
    }

    @After
    fun teardown() {
        server.shutdown()
    }

    @Test
    fun versionHeaderIsVersionNamePlusCodeInTheServersPattern() {
        assertThat(AppVersionHeader.NAME).isEqualTo("X-App-Version")
        assertThat(AppVersionHeader.value).isEqualTo("${BuildConfig.VERSION_NAME}+${BuildConfig.VERSION_CODE}")
        assertThat(AppVersionHeader.value).matches("^[0-9A-Za-z][0-9A-Za-z._-]{0,23}\\+[0-9]{1,9}$")
    }

    @Test
    fun dailyReportIsPostedAnonymouslyWithTheVersionHeader() = runBlocking<Unit> {
        server.enqueue(json("""{"ok":true,"recorded":false}"""))

        val result = api.postDaily(body())

        // recorded=false (the server's per-IP cap) still counts as delivered.
        assertThat(result).isEqualTo(UsageDailyResult.ACCEPTED)
        val request = server.takeRequest()
        assertThat(request.method).isEqualTo("POST")
        assertThat(request.path).isEqualTo("/api/usage/daily")
        assertThat(request.getHeader("Authorization")).isNull()
        assertThat(request.getHeader("X-App-Version")).isEqualTo(AppVersionHeader.value)
        assertThat(request.getHeader("Content-Type")).startsWith("application/json")
        val sent = Json.parseToJsonElement(request.body.readUtf8()).jsonObject
        assertThat(sent.keys).containsExactly(
            "schema",
            "app_version",
            "app_build",
            "android_api",
            "signed_in",
            "locale",
            "first_in_week",
            "first_in_month",
            "active_days_7",
            "active_days_28",
            "opens_prev_day",
            "install",
            "aqua_days",
        )
    }

    @Test
    fun okFalseOrClientErrorsAreRejectedAndNeverRetried() = runBlocking<Unit> {
        server.enqueue(json("""{"ok":false,"recorded":false}"""))
        assertThat(api.postDaily(body())).isEqualTo(UsageDailyResult.REJECTED)

        server.enqueue(MockResponse().setResponseCode(422).setBody("{}"))
        assertThat(api.postDaily(body())).isEqualTo(UsageDailyResult.REJECTED)
        assertThat(server.requestCount).isEqualTo(2)
    }

    @Test
    fun serverTroubleIsRetryable() = runBlocking<Unit> {
        // An ordinary POST gets one interceptor retry on 503 before giving up.
        server.enqueue(MockResponse().setResponseCode(503))
        server.enqueue(MockResponse().setResponseCode(503))
        assertThat(api.postDaily(body())).isEqualTo(UsageDailyResult.RETRY)

        server.enqueue(MockResponse().setResponseCode(500))
        assertThat(api.postDaily(body())).isEqualTo(UsageDailyResult.RETRY)
    }

    @Test
    fun offlineIsRetryable() = runBlocking<Unit> {
        // Nothing listens on port 1: the connection is refused.
        val offline = PlantApiUsageDailyApi(PlantApiClient("http://127.0.0.1:1/"))

        assertThat(offline.postDaily(body())).isEqualTo(UsageDailyResult.RETRY)
    }

    @Test
    fun everyAppApiRequestCarriesTheVersionHeader() = runBlocking<Unit> {
        server.enqueue(MockResponse().setResponseCode(404))
        server.enqueue(MockResponse().setResponseCode(200))

        client.speciesInfo("Ficus lyrata")
        assertThat(client.probeReachable()).isTrue()

        val lookup = server.takeRequest()
        assertThat(lookup.path).startsWith("/api/species-info")
        assertThat(lookup.getHeader("X-App-Version")).isEqualTo(AppVersionHeader.value)
        val probe = server.takeRequest()
        assertThat(probe.path).isEqualTo("/api/health")
        assertThat(probe.getHeader("X-App-Version")).isEqualTo(AppVersionHeader.value)
    }

    @Test
    fun accountServiceRequestsNeverCarryTheVersionHeader() = runBlocking<Unit> {
        val account = AccountApiClient(server.url("/id/").toString())
        server.enqueue(
            json(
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

        account.registerEmail("gardener@example.com", "correct horse garden staple", FakeAccountApi.INSTALLATION_ID)

        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/id/v1/auth/email/register")
        assertThat(request.getHeader("X-App-Version")).isNull()
    }

    private fun body() = UsageDailyRequest(
        schema = 1,
        appVersion = BuildConfig.VERSION_NAME,
        appBuild = BuildConfig.VERSION_CODE,
        androidApi = 34,
        signedIn = true,
        locale = "en",
        firstInWeek = true,
        firstInMonth = false,
        activeDays7 = 1,
        activeDays28 = 1,
        opensPrevDay = 0,
        install = false,
        aquaDays = listOf(UsageAquaDay(day = "2026-11-26", scans = 1, abstained = 1, classes = emptyMap())),
    )

    private fun json(body: String): MockResponse = MockResponse()
        .setResponseCode(200)
        .setHeader("Content-Type", "application/json")
        .setBody(body)
}
