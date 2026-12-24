package com.plantdiseases.app.util.live

import android.app.Application
import android.os.Looper
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.repository.LiveScanStore
import java.io.File
import java.time.Duration
import kotlinx.coroutines.runBlocking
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

    private fun publish(owner: String? = "owner"): LiveResultSession {
        val candidates = LiveCandidates()
        val ledger = EvidenceLedger()
        ledger.observe(123L, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
        candidates.offer(42, ledger, 123L, resultBox, byteArrayOf(7))
        val report = LiveSessionReport("test", 500L, 3, 5.0, 0)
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
    fun aGuestsPassHasNoOwnerAndWaitsForItsFirstRequest() {
        val session = publish(owner = null)
        assertNull(session.owner)
        assertEquals(ReviewStage.SENDING, session.stage.value)
        assertTrue(session.data.value.rows.single().waiting)
        assertFalse(session.data.value.complete)
        assertEquals(ResendState.NONE, session.resend.value)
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
                val unanswered = publish()
                unanswered.review.begin()
                unanswered.merge(LiveConfirmation(true, listOf(liveAnswer("pests").copy(available = false))))
                unanswered.save(store)
                assertEquals(SaveState.NONE, unanswered.saved.value)
                val session = publish()
                session.review.begin()
                session.review.receive(0, liveAnswer("pests"))
                session.save(store)
                assertEquals(SaveState.NONE, session.saved.value)
                assertTrue(store.history().isEmpty())
                session.merge(LiveConfirmation(true, listOf(liveAnswer("pests"))))
                session.save(store)
                session.save(store)
                assertEquals(SaveState.SAVED, session.saved.value)
                assertEquals("pests", store.history().single().card.classKey)
                assertArrayEquals(byteArrayOf(7), store.leafPhoto(session.review.passId, 0).readBytes())
            }
        } finally {
            db.close()
        }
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
        partial.merge(LiveConfirmation(true, listOf(frontier, frontier)))
        assertTrue(partial.failed)
        assertNull(partial.leaves().map { it.row() }.single().family)
        val accepted = publish()
        accepted.review.begin()
        accepted.merge(LiveConfirmation(true, listOf(frontier)))
        accepted.merge(LiveConfirmation(true, listOf(liveAnswer("healthy"))))
        assertFalse(accepted.failed)
        assertEquals(frontier, accepted.leaves().map { it.row() }.single().answer)
        holder.close(accepted)
        assertNull(accepted.review.answer(42))
        assertTrue(accepted.leaves().map { it.row() }.isEmpty())
    }
}
