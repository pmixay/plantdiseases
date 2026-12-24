package com.plantdiseases.app.util.live

import android.app.Application
import android.os.Looper
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveScanRecord
import com.plantdiseases.app.data.remote.PlantApiClient
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.testutil.FakeAccountApi
import com.plantdiseases.app.testutil.awaitOnMainLooper
import com.plantdiseases.app.testutil.signedInAuth
import java.io.File
import java.time.Duration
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

    private fun publish(owner: String = "owner"): LiveResultSession {
        val candidates = LiveCandidates()
        val ledger = EvidenceLedger()
        ledger.observe(123L, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
        candidates.offer(42, ledger, 123L, resultBox, byteArrayOf(7))
        val report = LiveSessionReport("test", 500L, 3, 5.0, 0, covered = true)
        val review = LiveReview(report, candidates, byteArrayOf(1, 2))
        holder.publish(review, owner)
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

    @Test
    fun aRefusedBatchGoesOutAgainUnderTheSamePassIdAndOnlyThenAsksForTheName() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        val server = MockWebServer()
        server.start()
        try {
            val live = LiveScanRepository(PlantApiClient(server.url("/").toString()), signedInAuth())
            val store = LiveScanStore(db.liveScanDao(), File(context.filesDir, "resend_test"))
            val session = publish(FakeAccountApi.session().sessionId)
            val passId = session.review.passId
            server.enqueue(MockResponse().setResponseCode(503).setBody("{}"))
            session.start(live, store, "en")
            assertEquals(ReviewStage.SENDING, session.stage.value)
            awaitOnMainLooper { session.stage.value == ReviewStage.DONE }
            assertEquals(LiveProblem.BUSY, session.problem)
            assertEquals(SaveState.NONE, session.saved.value)
            // A name alone would cost a live scan.
            assertEquals(1, server.requestCount)

            server.enqueue(json("""{"available":true,"results":[$PESTS]}"""))
            server.enqueue(json("""{"available":true,"results":[{"scientific_name":"Ficus elastica","score":0.9}]}"""))
            session.resend(live, store, "en")
            assertNull(session.problem)
            awaitOnMainLooper { session.species != null && session.stage.value == ReviewStage.DONE }
            assertNull(session.problem)
            assertEquals(SaveState.SAVED, session.saved.value)
            assertEquals("pests", session.leaves().single().response?.classKey)
            assertEquals("Ficus elastica", session.species?.scientificName)
            assertEquals("Ficus elastica", runBlocking { store.find(passId) }?.speciesScientific)
            // Nothing more to send once the answers are here.
            session.resend(live, store, "en")
            assertEquals(ReviewStage.DONE, session.stage.value)
            assertEquals(3, server.requestCount)
            val requests = List(3) { server.takeRequest() }
            assertEquals(listOf(passId), requests.map { it.getHeader("X-Idempotency-Key") }.distinct())
            assertEquals(
                listOf("/api/live/confirm", "/api/live/confirm", "/api/live/identify"),
                requests.map { it.path?.substringBefore('?') },
            )
        } finally {
            current?.let(holder::close)
            server.shutdown()
            db.close()
        }
    }

    @Test
    fun closingThePageWhileTheNameIsLookedUpKeepsTheCheckedLeaves() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        val server = MockWebServer()
        server.start()
        try {
            val live = LiveScanRepository(PlantApiClient(server.url("/").toString()), signedInAuth())
            val store = LiveScanStore(db.liveScanDao(), File(context.filesDir, "early_save_test"))
            val session = publish(FakeAccountApi.session().sessionId)
            val passId = session.review.passId
            server.enqueue(json("""{"available":true,"results":[$PESTS]}"""))
            server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
            session.start(live, store, "en")
            awaitOnMainLooper { session.saved.value == SaveState.SAVED }
            assertEquals(ReviewStage.IDENTIFYING, session.stage.value)
            // Android taking the page away does not stop the lookup, the person does.
            holder.leave(session)
            assertSame(session, holder.find(passId))
            holder.close(session)
            val scan = requireNotNull(runBlocking { store.find(passId) })
            val leaf = LiveScanRecord.fromJson(scan.resultJson)?.leaves?.single()
            assertEquals("pests", leaf?.response?.classKey)
            assertNull(scan.speciesScientific)
        } finally {
            current?.let(holder::close)
            server.shutdown()
            db.close()
        }
    }

    private fun json(body: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(body)

    @Test
    fun aPassThatMayHaveBeenChargedIsNeverSentAgain() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        val server = MockWebServer()
        server.start()
        try {
            val live = LiveScanRepository(PlantApiClient(server.url("/").toString()), signedInAuth())
            val store = LiveScanStore(db.liveScanDao(), File(context.filesDir, "charged_test"))
            val session = publish(FakeAccountApi.session().sessionId)
            server.enqueue(MockResponse().setResponseCode(500).setBody("{}"))
            session.start(live, store, "en")
            awaitOnMainLooper { session.stage.value == ReviewStage.DONE }
            assertEquals(LiveProblem.FAILED, session.problem)
            session.resend(live, store, "en")
            assertEquals(ReviewStage.DONE, session.stage.value)
            assertEquals(1, server.requestCount)
        } finally {
            current?.let(holder::close)
            server.shutdown()
            db.close()
        }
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
        const val PESTS = """
            {"class_name":"pests","disease_name":"Pests","confidence":0.9,
             "all_probs":{"gray_mold_botrytis":0,"healthy":0.1,"leaf_scorch_underwatering":0,
              "leaf_spot":0,"not_a_plant":0,"nutrient_deficiency":0,"pests":0.9,
              "powdery_mildew":0,"viral_disease":0},
             "top_k":[{"class":"pests","confidence":0.9},{"class":"healthy","confidence":0.1}],
             "abstained":false,"verdict_status":"accepted"}
        """
    }
}
