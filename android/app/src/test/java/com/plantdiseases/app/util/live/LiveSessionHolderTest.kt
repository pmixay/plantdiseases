package com.plantdiseases.app.util.live

import android.app.Application
import android.os.Looper
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveViews
import com.plantdiseases.app.data.model.LiveScanRecord
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.testutil.FakeAccountApi
import com.plantdiseases.app.testutil.awaitOnMainLooper
import com.plantdiseases.app.testutil.signedInAuth
import com.plantdiseases.app.ui.common.refusedAGuest
import java.io.File
import java.time.Duration
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveSessionHolderTest {
    private val holder = LiveSessionHolder
    private var current: LiveResultSession? = null

    private fun publish(
        owner: String? = "owner",
        leaves: List<Int> = listOf(42),
        plantId: Long? = null,
        sides: Int = 1,
        sendsReport: Boolean = false,
    ): LiveResultSession {
        val candidates = LiveCandidates()
        for (id in leaves) {
            val ledger = EvidenceLedger()
            ledger.observe(123L, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
            candidates.offer(id, ledger, 123L, resultBox, byteArrayOf(7))
            candidates.keepSides(id, List(sides - 1) { LeafPhoto(byteArrayOf((8 + it).toByte()), resultBox, 800, 600) })
        }
        candidates.place(mapOf(42 to 1))
        val report = LiveSessionReport("test", 500L, 3, 5.0, 0, covered = true)
        val review = LiveReview(report, candidates, byteArrayOf(1, 2))
        holder.publish(review, owner, plantId, sendsReport)
        return requireNotNull(holder.find(review.passId)).also { current = it }
    }

    @After
    fun cleanUp() {
        current?.let(holder::close)
    }

    @Test
    fun recreationKeepsTheOriginalOverviewAndDoesNotClaimAgain() {
        val session = publish()
        val review = session.review
        assertNull(holder.find(null))
        assertNull(holder.find("other"))
        assertNull(review.takePlant())
        assertArrayEquals(byteArrayOf(1, 2), session.overview)
        assertArrayEquals(byteArrayOf(7), review.begin().single().jpeg)
        holder.publish(review, "owner")
        assertSame(session, holder.find(review.passId))
        assertTrue(review.begin().isEmpty())
        holder.close(session)
        holder.close(session)
        assertEquals(ReviewStage.CLOSED, session.stage.value)
        assertNull(session.overview)
        assertTrue(review.frames.isEmpty())
        assertNull(holder.find(review.passId))
        assertFalse(review.awaiting)
    }

    @Test
    fun unclaimedLaunchExpiresAndLateRepliesCannotRestoreFrames() {
        val session = publish()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMinutes(1))
        assertNull(holder.find(session.review.passId))
        assertNull(session.overview)
        session.merge(LiveConfirmation(true, listOf(liveAnswer("pests"))))
        assertTrue(session.leaves().map { it.row() }.isEmpty())
        assertEquals(ReviewStage.CLOSED, session.stage.value)
    }

    @Test
    fun newPassClearsOldFramesAndStaleCloseCannotAffectIt() {
        val old = publish()
        val next = publish()
        holder.close(old)
        assertNull(old.overview)
        assertTrue(old.review.frames.isEmpty())
        assertNull(holder.find(old.review.passId))
        assertSame(next, holder.find(next.review.passId))
        assertEquals(1, next.review.frames.size)
    }

    @Test
    fun onlyAFinishedCheckWithAnAnswerIsSaved() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        try {
            runBlocking {
                val store = LiveScanStore(db.liveScanDao(), File(context.filesDir, "holder_test"))
                val session = publish()
                session.review.begin()
                session.stage.value = ReviewStage.DONE
                session.save(store)
                assertEquals(SaveState.NONE, session.saved.value)
                session.stage.value = ReviewStage.CHECKING
                session.merge(LiveConfirmation(true, listOf(liveAnswer("pests"))))
                session.save(store)
                assertEquals(SaveState.NONE, session.saved.value)
                assertTrue(store.history().isEmpty())
                session.stage.value = ReviewStage.DONE
                session.save(store)
                session.save(store)
                assertEquals(SaveState.SAVED, session.saved.value)
                assertEquals(store.history().single().card.timestamp, session.savedAt)
                assertEquals("pests", store.history().single().card.classKey)
                assertArrayEquals(byteArrayOf(7), store.leafPhoto(session.review.passId, 0).readBytes())
            }
        } finally {
            db.close()
        }
    }

    /** A server, an empty scan history and a phone whose network the test switches. */
    private inner class Phone(auth: AuthRepository = signedInAuth()) : AutoCloseable {
        private val context = ApplicationProvider.getApplicationContext<Application>()
        private val db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        val server = MockWebServer().apply { start() }
        val online = MutableStateFlow(true)
        val live = LiveScanRepository(PlantApiClient(server.url("/").toString()), auth, online)
        val reports = mutableListOf<String>()
        val store = LiveScanStore(db.liveScanDao(), File(context.filesDir, "holder_network_test")) { reports += it }

        /** A garden plant that a scan can belong to. */
        fun plant() = runBlocking { db.plantDao().insert(PlantEntity(name = "Ficus")) }

        fun answer(vararg responses: MockResponse) = responses.forEach(server::enqueue)

        fun requests() = List(server.requestCount) { server.takeRequest() }

        override fun close() {
            current?.let(holder::close)
            server.shutdown()
            db.close()
        }
    }

    /** Also lets the pauses between two attempts pass. */
    private fun awaitAttempts(condition: () -> Boolean) = awaitOnMainLooper(10_000L) {
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(250))
        condition()
    }

    private fun json(body: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(body)

    private fun stream(vararg lines: String) = MockResponse()
        .setHeader("Content-Type", "application/x-ndjson")
        .setBody(lines.joinToString("") { "$it\n" })

    private fun busy() = MockResponse().setResponseCode(503).setBody("{}")

    private fun usedUp(plan: String) = MockResponse().setResponseCode(429)
        .setHeader("X-PlantDiseases-Plan", plan)
        .setHeader("X-Quota-Limit", "1")
        .setHeader("X-Quota-Remaining", "0")
        .setHeader("X-Quota-Reset-At", "2026-08-27T00:00:00Z")

    @Test
    fun aBusyServerIsAskedFourMoreTimesUnderTheSamePassIdAndThenThePersonDecides() = Phone().use { phone ->
        val plant = phone.plant()
        val session = publish(FakeAccountApi.session().sessionId, plantId = plant)
        val passId = session.review.passId
        phone.answer(busy(), busy(), busy(), busy(), busy())
        session.start(phone.live, phone.store, "en")
        assertEquals(ReviewStage.SENDING, session.stage.value)
        awaitAttempts { session.stage.value == ReviewStage.DONE }
        assertEquals(LiveProblem.BUSY, session.problem)
        assertEquals(SaveState.NONE, session.saved.value)
        // A network that was there all along is no reason to go on, and a name alone would cost a live scan.
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMinutes(1))
        assertFalse(session.waitingForNetwork.value)
        assertEquals(5, phone.server.requestCount)

        phone.answer(
            json("""{"available":true,"results":[$PESTS]}"""),
            json("""{"available":true,"results":[{"scientific_name":"Ficus elastica","score":0.9}]}"""),
        )
        session.resend(phone.live, phone.store, "en")
        assertNull(session.problem)
        awaitOnMainLooper { session.species != null && session.stage.value == ReviewStage.DONE }
        assertNull(session.problem)
        assertEquals(SaveState.SAVED, session.saved.value)
        assertEquals("pests", session.leaves().single().response?.classKey)
        assertEquals("Ficus elastica", session.species?.scientificName)
        val saved = requireNotNull(runBlocking { phone.store.find(passId) })
        assertEquals("Ficus elastica", saved.speciesScientific)
        assertEquals(plant, saved.plantId)
        // Nothing more to send once the answers are here.
        session.resend(phone.live, phone.store, "en")
        assertEquals(ReviewStage.DONE, session.stage.value)
        val requests = phone.requests()
        assertEquals(listOf(passId), requests.map { it.getHeader("X-Idempotency-Key") }.distinct())
        assertEquals(
            List(6) { "/api/live/confirm" } + "/api/live/identify",
            requests.map { it.path?.substringBefore('?') },
        )
    }

    @Test
    fun threeSidesOfALeafGetOneAnswerAndTheirPhotosAreSavedBehindTheOneItIsAbout() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId, sides = 3, sendsReport = true)
        val views = PESTS.replace("\"abstained\":false", "\"abstained\":false,\"views\":{\"judged\":3,\"agree\":2,\"lead\":1}")
        phone.answer(
            json("""{"available":true,"results":[$views]}"""),
            json("""{"available":true,"results":[]}"""),
        )
        session.start(phone.live, phone.store, "en")
        awaitAttempts { session.stage.value == ReviewStage.DONE }
        assertNull(session.problem)
        assertEquals("/api/live/confirm?views=3", phone.requests().first().path)
        val leaf = session.leaves().single()
        assertEquals(2, leaf.sides)
        assertEquals(LiveViews(3, 2, 1), leaf.response?.views)
        val passId = session.review.passId
        assertArrayEquals(byteArrayOf(8), phone.store.leafPhoto(passId, 0).readBytes())
        assertArrayEquals(byteArrayOf(7), phone.store.sidePhoto(passId, 0, 0).readBytes())
        assertArrayEquals(byteArrayOf(9), phone.store.sidePhoto(passId, 0, 1).readBytes())
        val saved = requireNotNull(runBlocking { phone.store.find(passId) }?.toResultData(phone.store))
        assertEquals(listOf(2), saved.sides.map { it.size })
        assertArrayEquals(byteArrayOf(9), saved.sides.single().last()())
        assertEquals(listOf(passId), phone.reports)
    }

    @Test
    fun onlyAnAdminsReportIsSentAndOnlyOnce() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId)
        phone.answer(
            json("""{"available":true,"results":[$PESTS]}"""),
            json("""{"available":true,"results":[]}"""),
        )
        session.start(phone.live, phone.store, "en")
        awaitAttempts { session.stage.value == ReviewStage.DONE }
        assertEquals(SaveState.SAVED, session.saved.value)
        assertTrue(phone.reports.isEmpty())
        // The page learned the role after the scan was saved, and asks again after a rotation.
        session.sendReport(phone.store)
        session.sendReport(phone.store)
        assertEquals(listOf(session.review.passId), phone.reports)
    }

    @Test
    fun anAnswerThatWasCutOffIsAskedForAgainByItself() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId)
        phone.answer(
            stream(LEAF),
            stream(LEAF, """{"event":"error","detail":"live_analysis_failed","retry":true}"""),
            stream(LEAF, """{"event":"done"}"""),
            json("""{"available":true,"results":[]}"""),
        )
        session.start(phone.live, phone.store, "en")
        awaitAttempts { session.stage.value == ReviewStage.DONE }
        assertNull(session.problem)
        assertEquals(1, session.answered.value)
        assertEquals("pests", session.leaves().single().response?.classKey)
        assertEquals(SaveState.SAVED, session.saved.value)
        assertEquals(4, phone.server.requestCount)
    }

    @Test
    fun aPassThatWasUploadedOnceIsNeverCalledNotSent() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId, leaves = listOf(42, 43))
        phone.answer(stream(LEAF))
        session.start(phone.live, phone.store, "en")
        awaitOnMainLooper { session.answered.value == 1 }
        // From here on no attempt gets a connection.
        phone.server.shutdown()
        awaitAttempts { session.stage.value == ReviewStage.DONE }
        assertEquals(0f, session.sent.value, 0f)
        assertEquals(LiveProblem.NO_ANSWER, session.problem)
        assertEquals("pests", session.leaves().first().response?.classKey)
        session.resend(phone.live, phone.store, "en")
        awaitAttempts { session.stage.value == ReviewStage.DONE }
        assertEquals(LiveProblem.NO_ANSWER, session.problem)
    }

    @Test
    fun theLeavesFillInWhileTheCheckRuns() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId, leaves = listOf(42, 43))
        val first = listOf("""{"event":"accepted","frames":2}""", LEAF).joinToString("") { "$it\n" }
        // The rest is shorter than the first part, so it comes after one pause.
        val rest = listOf("""{"event":"leaf","index":1,"result":null}""", """{"event":"done"}""").joinToString("") { "$it\n" }
        phone.answer(
            stream().setBody(first + rest).throttleBody(first.toByteArray().size.toLong(), 2, TimeUnit.SECONDS),
            json("""{"available":true,"results":[]}"""),
        )
        session.start(phone.live, phone.store, "en")
        awaitOnMainLooper { session.answered.value == 1 && session.stage.value == ReviewStage.CHECKING }
        assertEquals(SaveState.NONE, session.saved.value)
        val (answered, open) = session.leaves()
        assertEquals("pests", answered.response?.classKey)
        assertEquals(1, answered.band)
        assertNull(open.response)
        assertNull(open.band)
        awaitOnMainLooper(10_000L) { session.stage.value == ReviewStage.DONE }
        assertNull(session.problem)
        assertEquals(2, session.answered.value)
        assertEquals(SaveState.SAVED, session.saved.value)
    }

    @Test
    fun theNetworkThatComesBackSendsThePassByItself() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId)
        phone.online.value = false
        phone.answer(busy(), busy(), busy(), busy(), busy())
        session.start(phone.live, phone.store, "en")
        awaitAttempts { session.waitingForNetwork.value }
        assertEquals(ReviewStage.DONE, session.stage.value)
        assertTrue(session.problem?.canResend == true)
        phone.answer(
            json("""{"available":true,"results":[$PESTS]}"""),
            json("""{"available":true,"results":[]}"""),
        )
        phone.online.value = true
        awaitOnMainLooper { session.saved.value == SaveState.SAVED && session.stage.value == ReviewStage.DONE }
        assertNull(session.problem)
        assertFalse(session.waitingForNetwork.value)
        assertEquals(1, phone.requests().map { it.getHeader("X-Idempotency-Key") }.distinct().size)
    }

    @Test
    fun aRefusedGuestSendsTheSamePassAfterSigningIn() {
        val auth = signedInAuth()
        runBlocking { auth.logout() }
        Phone(auth).use { phone ->
            val session = publish(owner = null)
            phone.answer(usedUp("guest"))
            session.start(phone.live, phone.store, "en")
            awaitOnMainLooper { session.stage.value == ReviewStage.DONE }
            assertEquals(LiveProblem.LIMIT, session.problem)
            assertTrue(session.denial?.refusedAGuest() == true)

            runBlocking { auth.signIn(AuthProvider.YANDEX, "synthetic-provider-token") }
            phone.answer(
                json("""{"available":true,"results":[$PESTS]}"""),
                json("""{"available":true,"results":[]}"""),
            )
            session.resend(phone.live, phone.store, "en")
            assertNull(session.denial)
            awaitOnMainLooper { session.saved.value == SaveState.SAVED && session.stage.value == ReviewStage.DONE }
            val requests = phone.requests()
            assertEquals(1, requests.map { it.getHeader("X-Idempotency-Key") }.distinct().size)
            assertEquals(
                listOf(null, "Bearer access-1", "Bearer access-1"),
                requests.map { it.getHeader("Authorization") },
            )
        }
    }

    @Test
    fun aFinalRefusalIsNeverSentAgain() = Phone().use { phone ->
        val refusals = listOf(
            MockResponse().setResponseCode(409) to LiveProblem.ALREADY_USED,
            MockResponse().setResponseCode(413) to LiveProblem.FAILED,
            MockResponse().setResponseCode(429) to LiveProblem.NETWORK_LIMIT,
            usedUp("free") to LiveProblem.LIMIT,
        )
        refusals.forEachIndexed { index, (response, problem) ->
            val session = publish(FakeAccountApi.session().sessionId)
            phone.answer(response)
            session.start(phone.live, phone.store, "en")
            awaitAttempts { session.stage.value == ReviewStage.DONE }
            assertEquals(problem, session.problem)
            session.resend(phone.live, phone.store, "en")
            assertEquals(ReviewStage.DONE, session.stage.value)
            assertEquals(index + 1, phone.server.requestCount)
        }
    }

    @Test
    fun aPassWithoutAPhotoIsNotSent() = Phone().use { phone ->
        val session = publish(leaves = emptyList())
        session.start(phone.live, phone.store, "en")
        assertEquals(ReviewStage.DONE, session.stage.value)
        assertEquals(LiveProblem.NO_PHOTOS, session.problem)
        session.resend(phone.live, phone.store, "en")
        assertEquals(ReviewStage.DONE, session.stage.value)
        assertEquals(0, phone.server.requestCount)
    }

    @Test
    fun closingThePageWhileTheNameIsLookedUpKeepsTheCheckedLeaves() = Phone().use { phone ->
        val session = publish(FakeAccountApi.session().sessionId)
        val passId = session.review.passId
        phone.answer(
            json("""{"available":true,"results":[$PESTS]}"""),
            MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE),
        )
        session.start(phone.live, phone.store, "en")
        awaitOnMainLooper { session.saved.value == SaveState.SAVED }
        assertEquals(ReviewStage.IDENTIFYING, session.stage.value)
        // Android taking the page away does not stop the lookup, the person does.
        holder.leave(session)
        assertSame(session, holder.find(passId))
        holder.close(session)
        val scan = requireNotNull(runBlocking { phone.store.find(passId) })
        val leaf = LiveScanRecord.fromJson(scan.resultJson)?.leaves?.single()
        assertEquals("pests", leaf?.response?.classKey)
        assertNull(scan.speciesScientific)
    }

    @Test
    fun aPageTakenAwayKeepsAnOpenPassAndLetsGoOfASavedOne() {
        val session = publish()
        session.stage.value = ReviewStage.CHECKING
        holder.leave(session)
        assertFalse(session.watched)
        assertSame(session, holder.find(session.review.passId))
        session.stage.value = ReviewStage.DONE
        session.saved.value = SaveState.SAVED
        holder.leave(session)
        assertNull(holder.find(session.review.passId))
        assertEquals(ReviewStage.CLOSED, session.stage.value)
    }

    @Test
    fun onlyACompleteBatchExposesReasonsAndFrontierAnswers() {
        val session = publish()
        session.review.begin()
        val frontier = liveAnswer("pests", family = "frontier")
        session.merge(LiveConfirmation(true, listOf(frontier.copy(abstained = true))))
        val rejected = session.leaves().map { it.row() }.single()
        assertEquals(42, rejected.id)
        assertEquals("frontier", rejected.family)
        assertNull(rejected.answer)
        assertEquals(UnresolvedReason.ABSTAINED, rejected.reason)
        val partial = publish()
        partial.review.begin()
        assertFalse(partial.merge(LiveConfirmation(true, listOf(frontier, frontier))))
        assertNull(partial.leaves().map { it.row() }.single().family)
        val accepted = publish()
        accepted.review.begin()
        assertTrue(accepted.merge(LiveConfirmation(true, listOf(frontier))))
        assertFalse(accepted.merge(LiveConfirmation(true, listOf(liveAnswer("healthy")))))
        assertEquals(frontier, accepted.leaves().map { it.row() }.single().answer)
        holder.close(accepted)
        assertNull(accepted.review.answer(42))
        assertTrue(accepted.leaves().map { it.row() }.isEmpty())
    }

    private companion object {
        /** In one line, as a line of the streamed answer has to be. */
        val PESTS = """
            {"class_name":"pests","disease_name":"Pests","confidence":0.9,
             "all_probs":{"gray_mold_botrytis":0,"healthy":0.1,"leaf_scorch_underwatering":0,
              "leaf_spot":0,"not_a_plant":0,"nutrient_deficiency":0,"pests":0.9,
              "powdery_mildew":0,"viral_disease":0},
             "top_k":[{"class":"pests","confidence":0.9},{"class":"healthy","confidence":0.1}],
             "abstained":false,"verdict_status":"accepted"}
        """.trimIndent().replace("\n", "")
        val LEAF = """{"event":"leaf","index":0,"result":$PESTS}"""
    }
}
