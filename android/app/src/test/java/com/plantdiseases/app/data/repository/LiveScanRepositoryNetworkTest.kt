package com.plantdiseases.app.data.repository

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthenticationRequiredException
import com.plantdiseases.app.auth.InstallationIdProvider
import com.plantdiseases.app.auth.RefreshTokenVault
import com.plantdiseases.app.data.account.AccountApiException
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.data.remote.RetryInterceptor
import com.plantdiseases.app.testutil.FakeAccountApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.io.IOException
import java.util.UUID

/** Real Ktor requests against a local server for the two uploads of a pass and graph downloads. */
class LiveScanRepositoryNetworkTest {
    private lateinit var server: MockWebServer
    private lateinit var client: PlantApiClient
    private lateinit var accountApi: FakeAccountApi
    private lateinit var authRepository: AuthRepository
    private val sanitizedBytes = "only-sanitized-pixels".encodeToByteArray()
    private val passId = "3f2b8c1e-7a4d-4e6f-9b0a-1c2d3e4f5a6b"

    @Before
    fun setup() {
        server = MockWebServer()
        server.start()
        // Same retry policy as production, minus the wait: the tests that
        // drive a real 429/503 retry would otherwise sleep a second each.
        client = PlantApiClient(
            server.url("/").toString(),
            retryInterceptor = RetryInterceptor(maxRetries = 3, initialDelayMs = 1000, sleeper = {}),
        )
        accountApi = FakeAccountApi()
        authRepository = AuthRepository(accountApi, FakeVault(), FakeInstallationId)
        runBlocking { authRepository.signIn(AuthProvider.YANDEX, "synthetic-provider-token") }
    }

    @After
    fun teardown() {
        server.shutdown()
    }

    private fun validAnalysisBody(): String =
        """
        {"class_name":"leaf_spot","disease_name":"Leaf Spot","confidence":0.9,
         "all_probs":{"gray_mold_botrytis":0,"healthy":0.1,"leaf_scorch_underwatering":0,
          "leaf_spot":0.9,"not_a_plant":0,"nutrient_deficiency":0,"pests":0,
          "powdery_mildew":0,"viral_disease":0},
         "top_k":[{"class":"leaf_spot","confidence":0.9},{"class":"healthy","confidence":0.1}],
         "abstained":false,"verdict_status":"accepted"}
        """.trimIndent()

    @Test
    fun liveGraphPreservesManifestLengthAndRejectsMismatchedDownloads() {
        val graphs = LiveModelRepository(client, authRepository)
        val bytes = "graph".repeat(300)
        val length = bytes.length.toLong()
        server.enqueue(MockResponse().setHeader("Content-Type", "application/octet-stream").setBody(bytes))
        val downloaded = runBlocking {
            graphs.download("access-1", 320, length) { stream -> stream.readBytes().decodeToString() == bytes }
        }
        assertThat(downloaded).isTrue()
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/api/live/model?size=320")
        assertThat(request.getHeader("Authorization")).isEqualTo("Bearer access-1")
        assertThat(request.getHeader("Accept-Encoding")).isEqualTo("identity")

        val invalid = listOf(
            MockResponse().setHeader("Content-Type", "application/octet-stream").setBody(bytes.dropLast(1)),
            MockResponse().setHeader("Content-Type", "application/octet-stream").setChunkedBody(bytes, 200),
            MockResponse().setHeader("Content-Type", "application/json").setBody(bytes),
        )
        invalid.forEach { response ->
            server.enqueue(response)
            val installed = runBlocking {
                graphs.download("access-1", 320, length) { error("Unverified graph reached the installer") }
            }
            assertThat(installed).isFalse()
        }
    }

    @Test
    fun liveIdentifyUploadsOneWholeImageUnderThePassIdAcrossRefresh() {
        accountApi.refreshResult = FakeAccountApi.authenticated("access-2", "refresh-2")
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":true,"organ":"auto","results":[{"scientific_name":"Ficus elastica","score":0.92}]}"""),
        )
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val result = runBlocking { live.identifyWholePlant(sanitizedBytes, passId, "ru-RU", session).getOrThrow() }
        assertThat(result.available).isTrue()
        assertThat(result.results.single().scientificName).isEqualTo("Ficus elastica")
        val first = server.takeRequest()
        val second = server.takeRequest()
        assertThat(first.getHeader("Authorization")).isEqualTo("Bearer access-1")
        assertThat(second.getHeader("Authorization")).isEqualTo("Bearer access-2")
        for (request in listOf(first, second)) {
            assertThat(request.method).isEqualTo("POST")
            assertThat(request.path).isEqualTo("/api/live/identify?organ=auto&locale=ru")
            assertThat(request.getHeader("X-Idempotency-Key")).isEqualTo(passId)
            val body = request.body.readUtf8()
            assertThat(body.split("image/jpeg")).hasSize(2)
            assertThat(body.split("only-sanitized-pixels")).hasSize(2)
            assertThat(body.replace("\"", "")).contains("name=image")
            assertThat(body).doesNotContain("frames")
            assertThat(body).doesNotContain("training_consent")
        }
    }

    @Test
    fun liveIdentifyNeverUploadsForStaleSessionsOrOutOfBoundsImages() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        for (bytes in listOf(byteArrayOf(), ByteArray(1024 * 1024 + 1))) {
            val result = runBlocking { live.identifyWholePlant(bytes, passId, "en", session) }
            assertThat(result.exceptionOrNull()).isInstanceOf(IllegalArgumentException::class.java)
        }
        val stale = runBlocking { live.identifyWholePlant(sanitizedBytes, passId, "en", "previous-session") }
        assertThat(stale.exceptionOrNull()).isInstanceOf(AuthenticationRequiredException::class.java)
        val unnamed = runBlocking { live.identifyWholePlant(sanitizedBytes, "not-a-uuid", "en", session) }
        assertThat(unnamed.exceptionOrNull()).isInstanceOf(IllegalArgumentException::class.java)
        assertThat(server.requestCount).isEqualTo(0)
    }

    @Test
    fun aGuestSendsBothUploadsWithoutAnAccount() {
        val guest = LiveScanRepository(client, guestAuth(), flowOf(true))
        server.enqueue(stream(accepted(1), leaf(0), DONE))
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json").setBody("""{"available":true,"results":[]}"""),
        )
        val confirmed = runBlocking { guest.confirm(listOf(sanitizedBytes), passId, null) }
        val named = runBlocking { guest.identifyWholePlant(sanitizedBytes, passId, "en", null) }
        assertThat(confirmed.isSuccess).isTrue()
        assertThat(named.isSuccess).isTrue()
        repeat(2) {
            val request = server.takeRequest()
            assertThat(request.getHeader("Authorization")).isNull()
            assertThat(request.getHeader("X-Idempotency-Key")).isEqualTo(passId)
        }
        // Without the open switch the server asks a guest to sign in. That is final.
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        val closed = runBlocking { guest.confirm(listOf(sanitizedBytes), passId, null) }.exceptionOrNull()
        assertThat((closed as AccountApiException).statusCode).isEqualTo(401)
        assertThat(server.requestCount).isEqualTo(3)
    }

    @Test
    fun onlyAnAccountThatSignedOutLosesItsPass() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        assertThat(live.isCurrent(session)).isTrue()
        assertThat(live.isCurrent("previous-session")).isFalse()
        assertThat(live.isCurrent(null)).isTrue()
        val guest = LiveScanRepository(client, guestAuth(), flowOf(true))
        assertThat(guest.isCurrent(null)).isTrue()
        assertThat(guest.isCurrent(session)).isFalse()
        runBlocking {
            assertThat(live.account.first()).isEqualTo(session)
            assertThat(guest.account.first()).isNull()
        }
    }

    @Test
    fun anAccountThatCannotBeCheckedKeepsItsPass() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        accountApi.onRefresh = { throw IOException("offline") }
        accountApi.refreshResult = FakeAccountApi.authenticated("access-2", "refresh-2")
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        // The first refresh fails and locks the account. The next try has to unlock it before it can send.
        repeat(2) {
            val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
            assertThat(error).isInstanceOf(LiveRetryException::class.java)
        }
        assertThat(accountApi.refreshCalls).isEqualTo(2)
        assertThat(server.requestCount).isEqualTo(1)
        assertThat(live.isCurrent(session)).isTrue()
        assertThat(live.isCurrent("previous-session")).isFalse()

        accountApi.onRefresh = {}
        server.enqueue(stream(accepted(1), leaf(0), DONE))
        val sent = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }
        assertThat(sent.isSuccess).isTrue()
        assertThat(server.requestCount).isEqualTo(2)
        server.takeRequest()
        val retry = server.takeRequest()
        assertThat(retry.getHeader("Authorization")).isEqualTo("Bearer access-2")
        assertThat(retry.getHeader("X-Idempotency-Key")).isEqualTo(passId)
    }

    @Test
    fun aLockedAccountIsRestoredOnceAndOnlyForItsOwnPass() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        accountApi.onRefresh = { throw IOException("offline") }
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }
        assertThat(accountApi.refreshCalls).isEqualTo(1)

        accountApi.onRefresh = { delay(50) }
        val foreign = runBlocking { live.confirm(listOf(sanitizedBytes), passId, "previous-session") }
        assertThat(foreign.isFailure).isTrue()
        assertThat(accountApi.refreshCalls).isEqualTo(1)
        repeat(2) {
            server.enqueue(
                MockResponse().setHeader("Content-Type", "application/json").setBody("""{"available":true,"results":[]}"""),
            )
        }
        val answers = runBlocking {
            List(2) { async { live.identifyWholePlant(sanitizedBytes, passId, "en", session) } }.awaitAll()
        }
        assertThat(answers.all { it.isSuccess }).isTrue()
        assertThat(accountApi.refreshCalls).isEqualTo(2)
    }

    @Test
    fun aRevokedAccountLosesItsPass() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        accountApi.onRefresh = { throw AccountApiException(401, "session_revoked") }
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
        assertThat(error).isInstanceOf(AuthenticationRequiredException::class.java)
        assertThat(live.isCurrent(session)).isFalse()
    }

    @Test
    fun liveIdentifyKeepsUnavailableDistinctFromLiveScanQuotaDenial() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":false,"results":[],"source":"skipped_nap","organ":"auto"}"""),
        )
        val result = runBlocking { live.identifyWholePlant(sanitizedBytes, passId, "en", session).getOrThrow() }
        assertThat(result.available).isFalse()
        assertThat(result.wasRejectedAsNotAPlant).isTrue()
        server.enqueue(
            MockResponse().setResponseCode(429)
                .setHeader("X-PlantDiseases-Plan", "free")
                .setHeader("X-Quota-Limit", "5")
                .setHeader("X-Quota-Remaining", "0")
                .setHeader("X-Quota-Reset-At", "2026-08-27T00:00:00Z"),
        )
        val other = UUID.randomUUID().toString()
        val error = runBlocking { live.identifyWholePlant(sanitizedBytes, other, "en", session) }.exceptionOrNull()
        assertThat((error as QuotaExhaustedException).feature).isEqualTo(MeteredFeature.LIVE_SCAN)
        assertThat(error.guest).isFalse()
        assertThat(server.requestCount).isEqualTo(2)
        assertThat(server.takeRequest().getHeader("X-Idempotency-Key")).isEqualTo(passId)
        assertThat(server.takeRequest().getHeader("X-Idempotency-Key")).isEqualTo(other)
    }

    @Test
    fun onePassSendsItsBatchAndItsIdentificationUnderOneOperationId() {
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json").setBody(
                """{"available":true,"results":[${validAnalysisBody()}],
                    "frontier":{"status":"unavailable","requested":1,"frames":[]}}""",
            ),
        )
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":true,"organ":"auto","results":[]}"""),
        )
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val confirmed = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session).getOrThrow() }
        runBlocking { live.identifyWholePlant(sanitizedBytes, passId, "en", session).getOrThrow() }
        assertThat(confirmed.frontier?.status).isEqualTo("unavailable")
        val batch = server.takeRequest()
        val named = server.takeRequest()
        assertThat(batch.path).isEqualTo("/api/live/confirm")
        assertThat(named.path).isEqualTo("/api/live/identify?organ=auto&locale=en")
        assertThat(batch.getHeader("X-Idempotency-Key")).isEqualTo(passId)
        assertThat(named.getHeader("X-Idempotency-Key")).isEqualTo(passId)
    }

    @Test
    fun liveConfirmUsesOneAuthenticatedMultipartRequestIdAcrossRefresh() {
        accountApi.refreshResult = FakeAccountApi.authenticated("access-2", "refresh-2")
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":true,"results":[${validAnalysisBody()},${validAnalysisBody()}]}"""),
        )
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val frames = listOf("first-frame".encodeToByteArray(), "second-frame".encodeToByteArray())
        val result = runBlocking { live.confirm(frames, passId, FakeAccountApi.session().sessionId).getOrThrow() }
        assertThat(result.results).hasSize(2)
        val first = server.takeRequest()
        val retry = server.takeRequest()
        assertThat(first.path).isEqualTo("/api/live/confirm")
        assertThat(first.getHeader("Authorization")).isEqualTo("Bearer access-1")
        assertThat(retry.getHeader("Authorization")).isEqualTo("Bearer access-2")
        assertThat(first.getHeader("X-Idempotency-Key")).isEqualTo(passId)
        assertThat(retry.getHeader("X-Idempotency-Key")).isEqualTo(passId)
        for (request in listOf(first, retry)) {
            val body = request.body.readUtf8()
            assertThat(body).contains("image/jpeg")
            assertThat(body).contains("first-frame")
            assertThat(body.indexOf("second-frame")).isGreaterThan(body.indexOf("first-frame"))
            assertThat(body).doesNotContain("training_consent")
        }
    }

    @Test
    fun liveConfirmRejectsInvalidBatchesAndStaleSessionsBeforeUploading() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val badBatches = listOf(
            emptyList(),
            listOf(byteArrayOf()),
            List(9) { sanitizedBytes },
            listOf(ByteArray(1024 * 1024 + 1)),
        )
        for (batch in badBatches) {
            val result = runBlocking { live.confirm(batch, passId, session) }
            assertThat(result.exceptionOrNull()).isInstanceOf(IllegalArgumentException::class.java)
        }
        val stale = runBlocking { live.confirm(listOf(sanitizedBytes), passId, "previous-session") }
        assertThat(stale.exceptionOrNull()).isInstanceOf(AuthenticationRequiredException::class.java)
        val unnamed = runBlocking { live.confirm(listOf(sanitizedBytes), "", session) }.exceptionOrNull()
        assertThat(unnamed).isInstanceOf(IllegalArgumentException::class.java)
        assertThat(server.requestCount).isEqualTo(0)
    }

    @Test
    fun theStreamedAnswerReportsEveryLeafAndEndsAsOneBatch() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val better = validAnalysisBody().replace("\"abstained\"", "\"family\":\"frontier\",\"abstained\"")
        server.enqueue(
            stream(
                accepted(2),
                leaf(1),
                """{"event":"wait"}""",
                """{"event":"something_new","value":1}""",
                leaf(0),
                leaf(1, better),
                """{"event":"done","frontier":{"status":"ran","requested":1,"frames":[{"index":1}]}}""",
            ),
        )
        val seen = mutableListOf<String>()
        val answer = runBlocking {
            live.confirm(listOf(sanitizedBytes, sanitizedBytes), passId, FakeAccountApi.session().sessionId) { update ->
                seen += when (update) {
                    LiveUpdate.Accepted -> "accepted"
                    is LiveUpdate.Leaf -> "${update.index} ${update.result.family}"
                }
            }.getOrThrow()
        }
        assertThat(seen).containsExactly("accepted", "1 gamma", "0 gamma", "1 frontier").inOrder()
        assertThat(answer.available).isTrue()
        assertThat(answer.results.map { it.family }).containsExactly("gamma", "frontier").inOrder()
        assertThat(answer.frontier?.status).isEqualTo("ran")
        assertThat(server.takeRequest().getHeader("Accept")).contains("application/x-ndjson")
    }

    @Test
    fun aPlainAnswerCountsAsTakenOnlyWhenTheLiveScanIsAvailable() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        for ((body, taken) in listOf(
            """{"available":true,"results":[${validAnalysisBody()}]}""" to 1,
            """{"available":false}""" to 0,
        )) {
            server.enqueue(MockResponse().setHeader("Content-Type", "application/json").setBody(body))
            var updates = 0
            val answer = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) { updates++ } }
            assertThat(answer.isSuccess).isTrue()
            assertThat(updates).isEqualTo(taken)
        }
    }

    @Test
    fun aCutOffOrBusyAnswerCanBeSentAgain() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val temporary = listOf(
            // First, on a fresh connection: OkHttp itself repeats a request that died on a reused one.
            MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST) to null,
            stream(accepted(1), leaf(0)) to null,
            stream(accepted(1), leaf(0), DONE).setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY) to null,
            stream(accepted(1), """{"event":"error","detail":"live_analysis_failed","retry":true}""") to null,
            MockResponse().setResponseCode(502) to null,
            MockResponse().setResponseCode(503).setHeader("Retry-After", "3") to 3_000L,
            MockResponse().setResponseCode(504) to null,
            MockResponse().setResponseCode(503).setHeader("Retry-After", "900") to 30_000L,
            MockResponse().setResponseCode(429).setHeader("Retry-After", "2") to 2_000L,
        )
        temporary.forEachIndexed { index, (response, wait) ->
            server.enqueue(response)
            val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
            assertThat(error).isInstanceOf(LiveRetryException::class.java)
            assertThat((error as LiveRetryException).retryAfterMs).isEqualTo(wait)
            // The caller decides about the retry. No layer below repeats the upload.
            assertThat(server.requestCount).isEqualTo(index + 1)
        }
        val gone = MockWebServer().apply { start() }
        val unreachable = LiveScanRepository(PlantApiClient(gone.url("/").toString()), authRepository, flowOf(false))
        gone.shutdown()
        val offline = runBlocking { unreachable.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
        assertThat(offline).isInstanceOf(LiveRetryException::class.java)
    }

    @Test
    fun aRefusedOrFailedPassIsFinal() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val refusals = listOf(400, 403, 409, 413).map { MockResponse().setResponseCode(it) } + listOf(
            // The daily limit per address: a 429 without a wait.
            MockResponse().setResponseCode(429),
            stream(accepted(1), """{"event":"error","detail":"live_analysis_failed","retry":false}"""),
            stream(accepted(1), DONE),
            stream(accepted(1), """{"event":"leaf","index":0,"result":{}}"""),
            stream(accepted(1), "not json"),
        )
        for (response in refusals) {
            server.enqueue(response)
            val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
            assertThat(error).isNotNull()
            assertThat(error).isNotInstanceOf(LiveRetryException::class.java)
        }
        assertThat(server.requestCount).isEqualTo(refusals.size)
    }

    @Test
    fun liveConfirmRejectsMismatchedOrPartialResponsesAndDoesNotRetryQuotaDenials() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        for (body in listOf("""{"available":true,"results":[]}""", """{"available":true,"results":[{}]}""")) {
            server.enqueue(MockResponse().setHeader("Content-Type", "application/json").setBody(body))
            val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
            assertThat(error).isInstanceOf(InvalidAnalysisResponseException::class.java)
        }
        server.enqueue(
            MockResponse().setResponseCode(429)
                .setHeader("X-PlantDiseases-Plan", "free")
                .setHeader("X-Quota-Limit", "5")
                .setHeader("X-Quota-Remaining", "0")
                .setHeader("X-Quota-Reset-At", "2026-08-27T00:00:00Z"),
        )
        val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
        assertThat((error as QuotaExhaustedException).feature).isEqualTo(MeteredFeature.LIVE_SCAN)
        assertThat(server.requestCount).isEqualTo(3)
    }

    private fun guestAuth() = AuthRepository(accountApi, FakeVault(), FakeInstallationId).also { auth ->
        runBlocking { auth.restore() }
    }

    private fun stream(vararg lines: String) = MockResponse()
        .setHeader("Content-Type", "application/x-ndjson")
        .setChunkedBody(lines.joinToString("") { "$it\n" }, 100)

    private fun accepted(frames: Int) = """{"event":"accepted","frames":$frames}"""

    private fun leaf(index: Int, body: String = validAnalysisBody()) =
        """{"event":"leaf","index":$index,"result":${body.replace("\n", "")}}"""

    private companion object {
        const val DONE = """{"event":"done","frontier":{"status":"not_needed","requested":0,"frames":[]}}"""
    }

    private class FakeVault : RefreshTokenVault {
        private var token: String? = null
        private var pendingRotationId: String? = null

        override fun read(): String? = token

        override fun prepareRefresh(): com.plantdiseases.app.auth.PreparedRefresh? = token?.let {
            val rotationId = pendingRotationId
                ?: "00000000-0000-4000-8000-000000000010".also { id -> pendingRotationId = id }
            com.plantdiseases.app.auth.PreparedRefresh(it, rotationId)
        }

        override fun write(token: String) {
            this.token = token
            pendingRotationId = null
        }

        override fun clear() {
            token = null
            pendingRotationId = null
        }
    }

    private object FakeInstallationId : InstallationIdProvider {
        override fun get(): String = "00000000-0000-4000-8000-000000000099"

        override fun rotate() = Unit
    }
}
