package com.plantdiseases.app.data.repository

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.AuthState
import com.plantdiseases.app.auth.AuthenticationRequiredException
import com.plantdiseases.app.auth.InstallationIdProvider
import com.plantdiseases.app.auth.RefreshTokenVault
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.data.remote.RetryInterceptor
import com.plantdiseases.app.testutil.FakeAccountApi
import com.plantdiseases.app.testutil.FakeScanDao
import com.plantdiseases.app.util.live.passesByItself
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.io.IOException
import java.util.Collections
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
        val graphs = LiveModelRepository(client, authRepository, ScanRepository(FakeScanDao(), client))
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
        val signedOut = runBlocking { guest().identifyWholePlant(sanitizedBytes, passId, "en", session) }
        assertThat(stale.exceptionOrNull()).isInstanceOf(AuthenticationRequiredException::class.java)
        assertThat(signedOut.exceptionOrNull()).isInstanceOf(AuthenticationRequiredException::class.java)
        val unnamed = runBlocking { live.identifyWholePlant(sanitizedBytes, "not-a-uuid", "en", session) }
        assertThat(unnamed.exceptionOrNull()).isInstanceOf(IllegalArgumentException::class.java)
        assertThat(server.requestCount).isEqualTo(0)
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
        val session = FakeAccountApi.session().sessionId
        val frames = listOf("first-frame".encodeToByteArray(), "second-frame".encodeToByteArray())
        val sent = Collections.synchronizedList(mutableListOf<Float>())
        val result = runBlocking { live.confirm(frames, passId, session, onSent = { sent += it }).getOrThrow() }
        assertThat(result.results).hasSize(2)
        // The refused attempt does not count as sent, and the second one starts at zero.
        assertThat(sent.first()).isEqualTo(0f)
        assertThat(sent.last()).isEqualTo(1f)
        assertThat(sent.lastIndexOf(0f)).isGreaterThan(sent.indexOf(1f))
        assertThat(sent.all { it in 0f..1f }).isTrue()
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
    fun severalPhotosOfALeafGetOneAnswer() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":true,"results":[${validAnalysisBody()},${validAnalysisBody()}]}"""),
        )
        val frames = List(5) { sanitizedBytes }
        val result = runBlocking { live.confirm(frames, passId, session, views = listOf(3, 2)).getOrThrow() }
        assertThat(result.results).hasSize(2)
        val request = server.takeRequest()
        assertThat(request.requestUrl?.queryParameter("views")).isEqualTo("3,2")
        assertThat(request.body.readUtf8().split("only-sanitized-pixels")).hasSize(6)
        // A batch that does not add up never leaves the phone.
        val wrong = listOf(listOf(3, 3), listOf(4, 1), listOf(5, 0), List(9) { 1 }, emptyList())
        for (views in wrong) {
            val error = runBlocking { live.confirm(frames, passId, session, views = views) }.exceptionOrNull()
            assertThat(error).isInstanceOf(IllegalArgumentException::class.java)
        }
        assertThat(server.requestCount).isEqualTo(1)
    }

    @Test
    fun anAdminsReportGoesUnderItsPassId() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        fun answer(body: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(body)
        server.enqueue(answer("""{"stored":true}"""))
        val report = """{"device_model":"demo","tracks":[]}"""
        assertThat(runBlocking { live.sendReport(passId, report) }.isSuccess).isTrue()
        val request = server.takeRequest()
        assertThat(request.path).isEqualTo("/api/live/report?platform=android")
        assertThat(request.getHeader("Authorization")).isEqualTo("Bearer access-1")
        assertThat(request.getHeader("X-Idempotency-Key")).isEqualTo(passId)
        assertThat(request.getHeader("Content-Type")).contains("application/json")
        assertThat(request.body.readUtf8()).isEqualTo(report)

        // A full disk may have room later. A server without this route, or a lost role, ends it.
        server.enqueue(answer("""{"stored":false}"""))
        val full = runBlocking { live.sendReport(passId, report) }.exceptionOrNull()
        assertThat(full?.passesByItself).isTrue()
        for (status in listOf(403, 404)) {
            server.enqueue(answer("{}").setResponseCode(status))
            val refused = runBlocking { live.sendReport(passId, report) }.exceptionOrNull()
            assertThat(refused).isNotNull()
            assertThat(refused?.passesByItself).isFalse()
        }
    }

    @Test
    fun oneBrokenAnswerLeavesTheOtherLeavesOfThePass() {
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":true,"results":[${validAnalysisBody()},{}]}"""),
        )
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val result = runBlocking { live.confirm(listOf(sanitizedBytes, sanitizedBytes), passId, session).getOrThrow() }
        assertThat(result.results.map { it.available }).containsExactly(true, false).inOrder()
        assertThat(result.results.first().classKey).isEqualTo("leaf_spot")
    }

    @Test
    fun aLostTokenRefreshKeepsThePassAndTheNextAttemptRestoresTheAccount() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val sent = Collections.synchronizedList(mutableListOf<Float>())
        accountApi.onRefresh = { throw IOException("No network") }
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        val lost = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session, onSent = { sent += it }) }
        assertThat(lost.isFailure).isTrue()
        assertThat(sent.last()).isEqualTo(0f)
        assertThat(authRepository.state.value).isInstanceOf(AuthState.Unavailable::class.java)
        assertThat(live.isCurrent(session)).isTrue()
        assertThat(live.isCurrent("previous-session")).isFalse()

        accountApi.onRefresh = {}
        accountApi.refreshResult = FakeAccountApi.authenticated("access-2", "refresh-2")
        server.enqueue(
            MockResponse().setHeader("Content-Type", "application/json")
                .setBody("""{"available":true,"results":[${validAnalysisBody()}]}"""),
        )
        assertThat(runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.isSuccess).isTrue()
        server.takeRequest()
        assertThat(server.takeRequest().getHeader("Authorization")).isEqualTo("Bearer access-2")
    }

    @Test
    fun aGuestSendsBothUploadsWithoutAnAccount() {
        val guest = guest()
        assertThat(runBlocking { guest.payer() }).isNull()
        server.enqueue(stream(leaf(0), DONE))
        server.enqueue(json("""{"available":true,"results":[]}"""))
        assertThat(runBlocking { guest.confirm(listOf(sanitizedBytes), passId, null) }.isSuccess).isTrue()
        assertThat(runBlocking { guest.identifyWholePlant(sanitizedBytes, passId, "en", null) }.isSuccess).isTrue()
        repeat(2) {
            val request = server.takeRequest()
            assertThat(request.getHeader("Authorization")).isNull()
            assertThat(request.getHeader("X-Idempotency-Key")).isEqualTo(passId)
        }
        // A closed server asks for an account. That is final.
        server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
        val closed = runBlocking { guest.confirm(listOf(sanitizedBytes), passId, null) }.exceptionOrNull()
        assertThat((closed as CommunityRequestException).statusCode).isEqualTo(401)
        assertThat(accountApi.refreshCalls).isEqualTo(0)
        assertThat(server.requestCount).isEqualTo(3)
    }

    @Test
    fun aGuestsLimitOffersTheSignIn() {
        server.enqueue(
            MockResponse().setResponseCode(429)
                .setHeader("X-PlantDiseases-Plan", "guest")
                .setHeader("X-Quota-Limit", "1")
                .setHeader("X-Quota-Remaining", "0")
                .setHeader("X-Quota-Reset-At", "2026-08-27T00:00:00Z"),
        )
        val error = runBlocking { guest().confirm(listOf(sanitizedBytes), passId, null) }.exceptionOrNull()
        assertThat((error as QuotaExhaustedException).feature).isEqualTo(MeteredFeature.LIVE_SCAN)
        assertThat(error.guest).isTrue()
    }

    @Test
    fun onlyAnAccountThatSignedOutLosesItsPass() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        assertThat(runBlocking { live.payer() }).isEqualTo(session)
        assertThat(live.isCurrent(session)).isTrue()
        assertThat(live.isCurrent("previous-session")).isFalse()
        // A guest's pass may be sent after signing in.
        assertThat(live.isCurrent(null)).isTrue()
        assertThat(guest().isCurrent(null)).isTrue()
        assertThat(guest().isCurrent(session)).isFalse()
    }

    @Test
    fun theStreamedAnswerReportsEveryLeafAndEndsAsOneBatch() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val better = validAnalysisBody().replace("\"abstained\"", "\"family\":\"frontier\",\"abstained\"")
        server.enqueue(
            stream(
                ACCEPTED,
                leaf(1),
                """{"event":"wait"}""",
                """{"event":"something_new","value":1}""",
                leaf(0),
                leaf(1, better),
                """{"event":"done","frontier":{"status":"ran","requested":1,"frames":[{"index":1}]}}""",
            ),
        )
        val seen = mutableListOf<Pair<Int, String>>()
        val answer = runBlocking {
            live.confirm(
                listOf(sanitizedBytes, sanitizedBytes),
                passId,
                FakeAccountApi.session().sessionId,
                onLeaf = { index, leaf -> seen += index to leaf.family },
            ).getOrThrow()
        }
        val plain = answer.results.first().family
        assertThat(seen).containsExactly(1 to plain, 0 to plain, 1 to "frontier").inOrder()
        assertThat(plain).isNotEqualTo("frontier")
        assertThat(answer.available).isTrue()
        assertThat(answer.results.last().family).isEqualTo("frontier")
        assertThat(answer.frontier?.status).isEqualTo("ran")
        assertThat(server.takeRequest().getHeader("Accept")).contains("application/x-ndjson")
    }

    @Test
    fun aBrokenOrMissingLeafOfTheStreamKeepsTheOthers() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        server.enqueue(stream(ACCEPTED, leaf(0), """{"event":"leaf","index":1,"result":{}}""", leaf(7), DONE))
        val seen = mutableListOf<Pair<Int, Boolean>>()
        val answer = runBlocking {
            live.confirm(
                List(3) { sanitizedBytes },
                passId,
                FakeAccountApi.session().sessionId,
                onLeaf = { index, leaf -> seen += index to leaf.available },
            ).getOrThrow()
        }
        assertThat(seen).containsExactly(0 to true, 1 to false).inOrder()
        assertThat(answer.results.map { it.available }).containsExactly(true, false, false).inOrder()
    }

    @Test
    fun aPlainAnswerIsStillRead() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        server.enqueue(json("""{"available":false}"""))
        val closed = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session).getOrThrow() }
        assertThat(closed.available).isFalse()
        server.enqueue(json("""{"available":true,"results":[${validAnalysisBody()}]}"""))
        val seen = mutableListOf<Int>()
        val whole = runBlocking {
            live.confirm(listOf(sanitizedBytes), passId, session, onLeaf = { index, _ -> seen += index }).getOrThrow()
        }
        assertThat(whole.results.single().classKey).isEqualTo("leaf_spot")
        assertThat(seen).isEmpty()
    }

    @Test
    fun aBusyServerSaysWhenThePassMayComeBack() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val temporary = listOf(
            stream(ACCEPTED, """{"event":"error","detail":"live_analysis_failed","retry":true}""") to null,
            MockResponse().setResponseCode(500) to null,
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
            // The caller decides about another attempt. No layer below repeats the upload.
            assertThat(server.requestCount).isEqualTo(index + 1)
        }
        server.enqueue(MockResponse().setResponseCode(503))
        val unnamed = runBlocking { live.identifyWholePlant(sanitizedBytes, passId, "en", session) }.exceptionOrNull()
        assertThat(unnamed).isInstanceOf(LiveRetryException::class.java)
    }

    @Test
    fun aStreamWithoutItsEndIsALostConnection() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val lost = listOf(
            // First, on a fresh connection: OkHttp itself repeats a request that died on a reused one.
            MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST),
            stream(ACCEPTED, leaf(0)),
            stream(ACCEPTED, leaf(0), DONE).setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY),
        )
        for (response in lost) {
            server.enqueue(response)
            val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
            assertThat(error).isInstanceOf(IOException::class.java)
        }
        assertThat(server.requestCount).isEqualTo(lost.size)
    }

    @Test
    fun aRefusedOrFailedPassIsFinal() {
        val live = LiveScanRepository(client, authRepository, flowOf(true))
        val session = FakeAccountApi.session().sessionId
        val refusals = listOf(400, 403, 409, 413, 422).map { MockResponse().setResponseCode(it) } + listOf(
            // The daily limit of one network: a 429 without a wait.
            MockResponse().setResponseCode(429),
            stream(ACCEPTED, """{"event":"error","detail":"live_analysis_failed","retry":false}"""),
            stream(ACCEPTED, DONE),
            stream(ACCEPTED, "not json"),
        )
        for (response in refusals) {
            server.enqueue(response)
            val error = runBlocking { live.confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
            assertThat(error).isNotNull()
            assertThat(error).isNotInstanceOf(LiveRetryException::class.java)
            assertThat(error).isNotInstanceOf(IOException::class.java)
        }
        assertThat(server.requestCount).isEqualTo(refusals.size)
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
        val signedOut = runBlocking { guest().confirm(listOf(sanitizedBytes), passId, session) }.exceptionOrNull()
        assertThat(signedOut).isInstanceOf(AuthenticationRequiredException::class.java)
        val unnamed = runBlocking { live.confirm(listOf(sanitizedBytes), "", session) }.exceptionOrNull()
        assertThat(unnamed).isInstanceOf(IllegalArgumentException::class.java)
        assertThat(server.requestCount).isEqualTo(0)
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

    /** The same server, seen by a phone nobody is signed in on. */
    private fun guest(): LiveScanRepository {
        val auth = AuthRepository(accountApi, FakeVault(), FakeInstallationId)
        runBlocking { auth.restore() }
        return LiveScanRepository(client, auth, flowOf(true))
    }

    private fun json(body: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(body)

    private fun stream(vararg lines: String) = MockResponse()
        .setHeader("Content-Type", "application/x-ndjson")
        .setChunkedBody(lines.joinToString("") { "$it\n" }, 100)

    private fun leaf(index: Int, body: String = validAnalysisBody()) =
        """{"event":"leaf","index":$index,"result":${body.replace("\n", "")}}"""

    private companion object {
        const val ACCEPTED = """{"event":"accepted","frames":1}"""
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
