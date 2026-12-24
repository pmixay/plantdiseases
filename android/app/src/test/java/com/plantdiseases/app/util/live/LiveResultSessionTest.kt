package com.plantdiseases.app.util.live

import android.app.Application
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.local.AppDatabase
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.data.model.IdentifyResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.SpeciesCandidate
import com.plantdiseases.app.data.repository.CommunityRequestException
import com.plantdiseases.app.data.repository.LiveRetryException
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.LiveUpdate
import com.plantdiseases.app.data.repository.LiveUploads
import com.plantdiseases.app.data.repository.MeteredFeature
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** One sent pass from its first upload to the saved scan, on virtual time. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveResultSessionTest {
    private val dispatcher = StandardTestDispatcher()
    private val pests = liveAnswer("pests")
    private val healthy = liveAnswer("healthy")
    private val uploads = FakeUploads()
    private lateinit var db: AppDatabase
    private lateinit var store: LiveScanStore
    private lateinit var session: LiveResultSession

    @Before
    fun setUp() {
        Dispatchers.setMain(dispatcher)
        val context = ApplicationProvider.getApplicationContext<Application>()
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        store = LiveScanStore(db.liveScanDao(), File(context.filesDir, "session_test"))
    }

    @After
    fun tearDown() {
        session.clear()
        db.close()
        Dispatchers.resetMain()
    }

    /** A pass over two leaves, 1 and 2, with a wide photo. */
    private fun open(owner: String? = "owner", plantId: Long? = null): LiveResultSession {
        val candidates = LiveCandidates()
        for (id in 1..2) {
            val ledger = EvidenceLedger()
            val time = 100L + id
            ledger.observe(time, mapOf("healthy" to 0.1f, "pests" to 0.9f), Quality(320, 200.0, 0.5f), false)
            candidates.offer(id, ledger, time, resultBox, byteArrayOf(id.toByte()))
        }
        val report = LiveSessionReport("test", 500L, 3, 5.0, 0)
        session = LiveResultSession(LiveReview(report, candidates, byteArrayOf(9)), owner, plantId)
        return session
    }

    private fun LiveResultSession.start() = start(uploads, store, "en")

    private fun LiveResultSession.classes() = data.value.rows.map { it.answer?.classKey }

    private fun quota(guest: Boolean) = QuotaExhaustedException(
        plan = "guest",
        limit = 1,
        remaining = 0,
        resetAt = "2026-12-24T00:00:00Z",
        feature = MeteredFeature.LIVE_SCAN,
        guest = guest,
    )

    @Test
    fun theSpeciesIsAskedOnlyOnceTheServerHasTakenThePass() = runTest {
        val accepted = CompletableDeferred<Unit>()
        val done = CompletableDeferred<Unit>()
        uploads.answer { update ->
            accepted.await()
            update(LiveUpdate.Accepted)
            done.await()
            Result.success(LiveConfirmation(true, listOf(pests, healthy)))
        }
        open().start()
        runCurrent()
        assertThat(uploads.identifiedBy).isEmpty()

        accepted.complete(Unit)
        runCurrent()
        assertThat(uploads.identifiedBy).containsExactly("owner")
        assertThat(session.data.value.species).isEqualTo(LiveSpecies("Ficus elastica", null))
        assertThat(session.stage.value).isEqualTo(ReviewStage.CHECKING)

        done.complete(Unit)
        session.saved.first { it != SaveState.NONE }
        assertThat(uploads.identifiedBy).hasSize(1)
        assertThat(store.find(session.review.passId)?.speciesScientific).isEqualTo("Ficus elastica")
    }

    @Test
    fun aRefusedOrLostCheckIsNeverFollowedByAnIdentification() = runTest {
        uploads.answer { Result.failure(CommunityRequestException(409)) }
        open().start()
        advanceUntilIdle()
        assertThat(session.stage.value).isEqualTo(ReviewStage.DONE)
        assertThat(session.failed).isTrue()
        assertThat(uploads.sentBy).hasSize(1)

        uploads.answer { Result.failure(LiveRetryException()) }
        open().start()
        advanceUntilIdle()
        assertThat(session.stage.value).isEqualTo(ReviewStage.CHECKING)
        assertThat(session.resend.value).isEqualTo(ResendState.OFFERED)
        assertThat(uploads.identifiedBy).isEmpty()
        assertThat(store.history()).isEmpty()
    }

    @Test
    fun aTemporaryFailureIsRepeatedWithTheSamePassAndGrowingWaits() = runTest {
        uploads.answer { Result.failure(LiveRetryException()) }
        open().start()
        advanceUntilIdle()
        assertThat(uploads.times).containsExactly(0L, 1_000L, 3_000L, 7_000L, 15_000L).inOrder()
        assertThat(uploads.passes.distinct()).containsExactly(session.review.passId)
        assertThat(uploads.photos.map { batch -> batch.map { it.single().toInt() } }.distinct())
            .containsExactly(listOf(1, 2))
        assertThat(session.failed).isFalse()
        assertThat(session.data.value.rows.all { it.waiting }).isTrue()
    }

    @Test
    fun theServersOwnWaitComesFirst() = runTest {
        uploads.answer {
            if (uploads.times.size == 1) {
                Result.failure(LiveRetryException(retryAfterMs = 3_000L))
            } else {
                Result.success(LiveConfirmation(true, listOf(pests, healthy)))
            }
        }
        open().start()
        session.saved.first { it != SaveState.NONE }
        assertThat(uploads.times).containsExactly(0L, 3_000L).inOrder()
        assertThat(session.saved.value).isEqualTo(SaveState.SAVED)
    }

    @Test
    fun theUserCanSendAPassAgainAfterTheRetriesRanOut() = runTest {
        uploads.answer { Result.failure(LiveRetryException()) }
        open().start()
        advanceUntilIdle()
        uploads.answer { Result.success(LiveConfirmation(true, listOf(pests, healthy))) }
        advanceTimeBy(600_000)
        assertThat(uploads.times).hasSize(5)

        session.resend()
        session.saved.first { it != SaveState.NONE }
        assertThat(uploads.times).hasSize(6)
        assertThat(uploads.passes.distinct()).hasSize(1)
        assertThat(session.resend.value).isEqualTo(ResendState.NONE)
        assertThat(session.failure).isNull()
        assertThat(store.history()).hasSize(1)
    }

    @Test
    fun aPassSendsItselfWhenTheNetworkComesBack() = runTest {
        uploads.online.value = false
        uploads.answer { Result.failure(LiveRetryException()) }
        open().start()
        advanceUntilIdle()
        assertThat(session.resend.value).isEqualTo(ResendState.WAITING_FOR_NETWORK)
        assertThat(uploads.times).hasSize(5)

        uploads.answer { Result.success(LiveConfirmation(true, listOf(pests, healthy))) }
        uploads.online.value = true
        session.saved.first { it != SaveState.NONE }
        assertThat(uploads.times).hasSize(6)
        assertThat(session.saved.value).isEqualTo(SaveState.SAVED)
    }

    @Test
    fun closingThePageDropsAPassThatWaits() = runTest {
        uploads.online.value = false
        uploads.answer { Result.failure(LiveRetryException()) }
        open().start()
        advanceUntilIdle()
        session.clear()
        uploads.online.value = true
        session.resend()
        advanceUntilIdle()
        assertThat(uploads.times).hasSize(5)
        assertThat(session.stage.value).isEqualTo(ReviewStage.CLOSED)
        assertThat(session.data.value.leaves).isEmpty()
        assertThat(session.resend.value).isEqualTo(ResendState.NONE)
        assertThat(store.history()).isEmpty()
    }

    @Test
    fun leavesAppearAsTheyAreAnsweredAndTheVerdictOnlyAtTheEnd() = runTest {
        val steps = List(3) { CompletableDeferred<Unit>() }
        val second = liveAnswer("pests", 0.93f, "frontier")
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            update(LiveUpdate.Leaf(1, healthy))
            steps[0].await()
            update(LiveUpdate.Leaf(0, healthy))
            steps[1].await()
            update(LiveUpdate.Leaf(0, second))
            steps[2].await()
            Result.success(LiveConfirmation(true, listOf(second, healthy)))
        }
        open().start()
        runCurrent()
        assertThat(session.classes()).containsExactly(null, "healthy").inOrder()
        assertThat(session.data.value.rows.map { it.waiting }).containsExactly(true, false).inOrder()
        assertThat(session.data.value.answered).isEqualTo(1)

        steps[0].complete(Unit)
        runCurrent()
        assertThat(session.classes()).containsExactly("healthy", "healthy").inOrder()
        assertThat(session.data.value.answered).isEqualTo(2)
        assertThat(session.data.value.complete).isFalse()

        steps[1].complete(Unit)
        runCurrent()
        assertThat(session.classes()).containsExactly("pests", "healthy").inOrder()
        assertThat(session.data.value.complete).isFalse()
        assertThat(session.saved.value).isEqualTo(SaveState.NONE)

        steps[2].complete(Unit)
        session.saved.first { it != SaveState.NONE }
        assertThat(session.data.value.complete).isTrue()
        assertThat(session.data.value.combined.main).isEqualTo(second)
    }

    @Test
    fun aCheckThatEndsHalfwayKeepsItsLeavesAndIsNotSaved() = runTest {
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            update(LiveUpdate.Leaf(0, pests))
            Result.failure(CommunityRequestException(409))
        }
        open().start()
        advanceUntilIdle()
        assertThat(session.stage.value).isEqualTo(ReviewStage.DONE)
        assertThat(session.failed).isTrue()
        assertThat(session.classes()).containsExactly("pests", null).inOrder()
        assertThat(session.data.value.rows.last().reason).isEqualTo(UnresolvedReason.MISSING)
        assertThat(session.data.value.complete).isFalse()
        assertThat(store.history()).isEmpty()
    }

    @Test
    fun aGuestOutOfScansCanSignInAndSendTheSamePass() = runTest {
        uploads.account.value = null
        uploads.answer { Result.failure(quota(guest = true)) }
        open(owner = null).start()
        advanceUntilIdle()
        assertThat(session.stage.value).isEqualTo(ReviewStage.DONE)
        assertThat(session.failed).isTrue()
        assertThat(session.denial).isInstanceOf(QuotaExhaustedException::class.java)
        assertThat(session.resend.value).isEqualTo(ResendState.NONE)
        assertThat(session.data.value.rows.any { it.waiting }).isFalse()

        val done = CompletableDeferred<Unit>()
        uploads.answer {
            done.await()
            Result.success(LiveConfirmation(true, listOf(pests, healthy)))
        }
        uploads.account.value = "signed-in"
        advanceUntilIdle()
        assertThat(session.resend.value).isEqualTo(ResendState.OFFERED)
        assertThat(uploads.sentBy).containsExactly(null as String?)
        assertThat(session.data.value.rows.any { it.waiting }).isFalse()

        session.resend()
        runCurrent()
        assertThat(session.stage.value).isEqualTo(ReviewStage.CHECKING)
        assertThat(session.data.value.rows.all { it.waiting }).isTrue()
        done.complete(Unit)
        session.saved.first { it != SaveState.NONE }
        assertThat(uploads.sentBy).containsExactly(null, "signed-in").inOrder()
        assertThat(uploads.passes.distinct()).hasSize(1)
        assertThat(session.failed).isFalse()
        assertThat(session.denial).isNull()
    }

    @Test
    fun aRetryNeverMovesThePassToAnotherPayer() = runTest {
        uploads.account.value = null
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            Result.failure(LiveRetryException())
        }
        open(owner = null).start()
        runCurrent()
        uploads.account.value = "signed-in"
        advanceUntilIdle()
        assertThat(uploads.sentBy.toSet()).containsExactly(null as String?)
        assertThat(uploads.identifiedBy.toSet()).containsExactly(null as String?)
    }

    @Test
    fun anAccountOutOfScansIsAFinalAnswer() = runTest {
        uploads.answer { Result.failure(quota(guest = false)) }
        open().start()
        advanceUntilIdle()
        assertThat(session.stage.value).isEqualTo(ReviewStage.DONE)
        assertThat(session.denial).isInstanceOf(QuotaExhaustedException::class.java)
        assertThat(session.resend.value).isEqualTo(ResendState.NONE)
        assertThat(uploads.sentBy).hasSize(1)
        assertThat(uploads.identifiedBy).isEmpty()
    }

    @Test
    fun aFailedIdentificationDoesNotTouchTheLeaves() = runTest {
        uploads.species = { Result.failure(LiveRetryException()) }
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            Result.success(LiveConfirmation(true, listOf(pests, healthy)))
        }
        open().start()
        runCurrent()
        assertThat(session.stage.value).isEqualTo(ReviewStage.IDENTIFYING)
        assertThat(session.data.value.complete).isTrue()
        session.stage.first { it == ReviewStage.DONE }
        assertThat(uploads.identifiedBy).hasSize(3)
        assertThat(session.failed).isFalse()
        assertThat(session.denial).isNull()
        assertThat(session.data.value.species).isNull()
        assertThat(session.saved.value).isEqualTo(SaveState.SAVED)
    }

    @Test
    fun aFinishedCheckIsSavedBeforeItsSpeciesIsKnown() = runTest {
        uploads.species = { CompletableDeferred<Result<IdentifyResponse>>().await() }
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            Result.success(LiveConfirmation(true, listOf(pests, healthy)))
        }
        open().start()
        session.saved.first { it != SaveState.NONE }
        assertThat(session.saved.value).isEqualTo(SaveState.SAVED)
        assertThat(session.stage.value).isEqualTo(ReviewStage.IDENTIFYING)
        // Leaving now loses the name and not the scan.
        session.clear()
        val saved = requireNotNull(store.find(session.review.passId))
        assertThat(saved.classKey).isEqualTo("pests")
        assertThat(saved.speciesScientific).isNull()
    }

    @Test
    fun aSpeciesThatArrivesLateIsAddedToTheSavedScan() = runTest {
        val named = CompletableDeferred<Unit>()
        uploads.species = {
            named.await()
            Result.success(IdentifyResponse(true, listOf(SpeciesCandidate("Ficus lyrata", listOf("Fiddle-leaf fig"), score = 0.9f))))
        }
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            Result.success(LiveConfirmation(true, listOf(pests, healthy)))
        }
        open().start()
        session.saved.first { it != SaveState.NONE }
        assertThat(session.data.value.species).isNull()
        named.complete(Unit)
        session.stage.first { it == ReviewStage.DONE }
        val saved = requireNotNull(store.find(session.review.passId))
        assertThat(saved.speciesScientific).isEqualTo("Ficus lyrata")
        assertThat(saved.speciesCommon).isEqualTo("Fiddle-leaf fig")
        assertThat(session.data.value.species).isEqualTo(LiveSpecies("Ficus lyrata", "Fiddle-leaf fig"))
    }

    @Test
    fun thePageStopsLookingForASlowSpecies() = runTest {
        uploads.species = { CompletableDeferred<Result<IdentifyResponse>>().await() }
        uploads.answer { update ->
            update(LiveUpdate.Accepted)
            Result.success(LiveConfirmation(true, listOf(pests, healthy)))
        }
        open().start()
        session.stage.first { it == ReviewStage.DONE }
        assertThat(dispatcher.scheduler.currentTime).isEqualTo(30_000L)
        assertThat(session.saved.value).isEqualTo(SaveState.SAVED)
    }

    @Test
    fun theScanKeepsItsPlantAndTheTimeItWasSaved() = runTest {
        val plant = db.plantDao().insert(PlantEntity(name = "Ficus"))
        uploads.answer { Result.success(LiveConfirmation(true, listOf(pests, healthy))) }
        open(plantId = plant).start()
        session.saved.first { it != SaveState.NONE }
        val saved = requireNotNull(store.find(session.review.passId))
        assertThat(saved.plantId).isEqualTo(plant)
        assertThat(session.savedAt).isEqualTo(saved.timestamp)
        session.save(store)
        assertThat(session.savedAt).isEqualTo(saved.timestamp)
    }

    @Test
    fun aPassOfASignedOutAccountIsNotSaved() = runTest {
        uploads.answer { Result.success(LiveConfirmation(true, listOf(pests, healthy))) }
        uploads.account.value = "someone-else"
        open().start()
        advanceUntilIdle()
        assertThat(session.stage.value).isEqualTo(ReviewStage.DONE)
        assertThat(store.history()).isEmpty()
    }

    /** Answers from a script, and records who asked for what and when. */
    private inner class FakeUploads : LiveUploads {
        override val online = MutableStateFlow(true)
        override val account = MutableStateFlow<String?>("owner")
        val sentBy = mutableListOf<String?>()
        val identifiedBy = mutableListOf<String?>()
        val passes = mutableListOf<String>()
        val photos = mutableListOf<List<ByteArray>>()
        val times = mutableListOf<Long>()
        var species: suspend () -> Result<IdentifyResponse> = {
            Result.success(IdentifyResponse(true, listOf(SpeciesCandidate("Ficus elastica", score = 0.9f))))
        }
        private var script: Script = { Result.failure(LiveRetryException()) }

        fun answer(script: Script) {
            this.script = script
        }

        override fun isCurrent(owner: String?) = owner == null || owner == account.value

        override suspend fun confirm(
            frames: List<ByteArray>,
            passId: String,
            sessionId: String?,
            onUpdate: suspend (LiveUpdate) -> Unit,
        ): Result<LiveConfirmation> {
            sentBy += sessionId
            passes += passId
            photos += frames
            times += dispatcher.scheduler.currentTime
            return script(onUpdate)
        }

        override suspend fun identifyWholePlant(
            jpeg: ByteArray,
            passId: String,
            locale: String,
            sessionId: String?,
        ): Result<IdentifyResponse> {
            identifiedBy += sessionId
            return species()
        }
    }
}

private typealias Script = suspend (update: suspend (LiveUpdate) -> Unit) -> Result<LiveConfirmation>
