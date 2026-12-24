package com.plantdiseases.app.util.live

import android.os.Handler
import android.os.Looper
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.SpeciesCandidate
import com.plantdiseases.app.data.repository.LiveRetryException
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.data.repository.LiveUpdate
import com.plantdiseases.app.data.repository.LiveUploads
import com.plantdiseases.app.data.repository.ProRequiredException
import com.plantdiseases.app.data.repository.QuotaExhaustedException
import com.plantdiseases.app.ui.common.MeteredAccessUi
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Main-thread handoff. A stale activity cannot acquire or close another pass. */
internal object LiveSessionHolder {
    private const val HANDOFF_TIMEOUT_MS = 30_000L
    private var active: LiveResultSession? = null

    /** [owner] is the account session that ran the pass, or null for a guest. */
    fun publish(review: LiveReview, owner: String?, plantId: Long? = null) {
        if (active?.review === review) return
        active?.clear()
        active = LiveResultSession(review, owner, plantId)
        // Android can silently suppress a launch as the camera moves into the background.
        // Capture only the ID. An attached session synchronously leaves SENDING in start().
        val id = review.passId
        Handler(Looper.getMainLooper()).postDelayed({
            find(id)?.takeIf { it.stage.value == ReviewStage.SENDING }?.let(::close)
        }, HANDOFF_TIMEOUT_MS)
    }

    fun find(passId: String?): LiveResultSession? = active?.takeIf { it.review.passId == passId }

    fun close(session: LiveResultSession) {
        if (active !== session) return
        active = null
        session.clear()
    }
}

/** In [IDENTIFYING] the leaves are done and being saved, and only the species is missing. */
internal enum class ReviewStage { SENDING, CHECKING, IDENTIFYING, DONE, CLOSED }

/** Whether the finished check has reached the phone's own scan history. */
internal enum class SaveState { NONE, SAVED, FAILED }

/** What a pass that could not be sent is waiting for. */
internal enum class ResendState {
    NONE,

    /** Only the user's "Send again" sends it. */
    OFFERED,

    /** "Send again" sends it, and so does the network when it comes back. */
    WAITING_FOR_NETWORK,
}

/** One owner for in-flight work across configuration changes. Never holds a view or activity. */
internal class LiveResultSession(
    val review: LiveReview,
    val owner: String?,
    /** The plant whose page started the scan. The saved scan is attached to it. */
    val plantId: Long? = null,
) {
    private val scope = MainScope()
    val stage = MutableStateFlow(ReviewStage.SENDING)
    val saved = MutableStateFlow(SaveState.NONE)

    /** When the scan was saved. Set before [saved] says so. */
    var savedAt: Long? = null
        private set
    var limitShown = false
    var saveErrorShown = false
    var overview = review.takePlant()
        private set

    /** The leaf check ended without an answer for every photo, or waits for a guest to sign in. */
    var failed = false
        private set

    /** Why, when the server or the network said so. */
    var failure: Throwable? = null
        private set
    val denial: Throwable? get() = failure?.takeIf(MeteredAccessUi::handles)
    var species: SpeciesCandidate? = null
        private set

    private val mutableData = MutableStateFlow(review.result(null))

    /** The leaves with their answers so far. */
    val data: StateFlow<LiveResultData> = mutableData.asStateFlow()

    private val mutableResend = MutableStateFlow(ResendState.NONE)
    val resend: StateFlow<ResendState> = mutableResend.asStateFlow()
    private var sendAgain: CompletableDeferred<Unit>? = null
    private var sender: Sender? = owner?.let(::Sender)
    private var identification: Job? = null
    private var identified = false

    fun leaves() = review.leaves()

    fun start(uploads: LiveUploads, store: LiveScanStore, locale: String) {
        if (stage.value != ReviewStage.SENDING) return
        val frames = review.begin().map { it.jpeg }
        stage.value = ReviewStage.CHECKING
        scope.launch {
            if (frames.isNotEmpty()) merge(check(uploads, frames, locale))
            if (!failed) finish(uploads, store)
            identification?.cancel()
            stage.value = ReviewStage.DONE
        }
    }

    /** Saves the paid leaf check before the wait for the species: closing the page then loses only a name. */
    private suspend fun finish(uploads: LiveUploads, store: LiveScanStore) {
        stage.value = ReviewStage.IDENTIFYING
        val known = species
        if (uploads.isCurrent(owner)) save(store)
        withTimeoutOrNull(SPECIES_WAIT_MS) { identification?.join() }
        val found = species.takeIf { it !== known && saved.value == SaveState.SAVED } ?: return
        withContext(NonCancellable) {
            store.setSpecies(review.passId, found.scientificName, found.displayCommonName)
        }
    }

    /** Send the photos of a pass that waits in [resend] again. Costs no second scan. */
    fun resend() {
        sendAgain?.complete(Unit)
    }

    /**
     * The server's whole answer, or null with [failure] set. While the pass can still be sent
     * again this does not return: the photos stay in memory until the page is closed.
     */
    private suspend fun check(uploads: LiveUploads, frames: List<ByteArray>, locale: String): LiveConfirmation? {
        while (true) {
            val payer = sender ?: Sender(uploads.account.first()).also { sender = it }
            val answer = retrying(RETRY_WAITS_MS) {
                uploads.confirm(frames, review.passId, payer.sessionId) { update ->
                    withContext(Dispatchers.Main.immediate) { receive(update, uploads, payer, locale) }
                }
            }
            failure = answer.exceptionOrNull() ?: return answer.getOrNull()
            when {
                failure is LiveRetryException -> awaitResend(uploads.online)
                failure.isGuestDenial() -> {
                    // Nothing was charged. The pass may go out as the account the guest signs in to.
                    failed = true
                    publish()
                    stage.value = ReviewStage.DONE
                    uploads.account.first { it != null }
                    sender = null
                    awaitResend(online = null)
                    failed = false
                    limitShown = false
                    publish()
                    stage.value = ReviewStage.CHECKING
                }
                else -> return null
            }
            failure = null
        }
    }

    private fun receive(update: LiveUpdate, uploads: LiveUploads, payer: Sender, locale: String) {
        when (update) {
            LiveUpdate.Accepted -> identify(uploads, payer, locale)
            is LiveUpdate.Leaf -> if (review.receive(update.index, update.result)) publish()
        }
    }

    /**
     * Runs beside the leaf check, once the server has taken the pass: sent earlier, it could
     * spend the scan on a species name alone. Its failure never touches the leaves.
     */
    private fun identify(uploads: LiveUploads, payer: Sender, locale: String) {
        val wide = overview ?: return
        if (identified || identification?.isActive == true) return
        identification = scope.launch {
            val response = retrying(RETRY_WAITS_MS.take(IDENTIFY_RETRIES)) {
                uploads.identifyWholePlant(wide, review.passId, locale, payer.sessionId)
            }.getOrNull() ?: return@launch
            identified = true
            species = response.takeIf { it.available }?.results
                ?.filter { !it.scientificName.isNullOrBlank() && it.score in 0f..1f && it.score > 0f }
                ?.maxByOrNull { it.score }
            publish()
        }
    }

    /** Suspends until the user, or the return of the network, sends the pass again. */
    private suspend fun awaitResend(online: Flow<Boolean>?) {
        val signal = CompletableDeferred<Unit>().also { sendAgain = it }
        mutableResend.value = ResendState.OFFERED
        val network = online?.let {
            scope.launch {
                var lost = false
                it.collect { reachable ->
                    if (reachable && lost) signal.complete(Unit)
                    lost = !reachable
                    mutableResend.value = if (lost) ResendState.WAITING_FOR_NETWORK else ResendState.OFFERED
                }
            }
        }
        signal.await()
        network?.cancel()
        sendAgain = null
        mutableResend.value = ResendState.NONE
    }

    /**
     * Runs once the whole batch is answered. Everything it needs is read before the
     * first suspension, and closing the page no longer cancels it from there on.
     */
    internal suspend fun save(store: LiveScanStore) {
        if (saved.value == SaveState.SAVED || !review.complete) return
        val result = review.result(plant())
        if (result.leaves.none { it.response?.available == true || it.second?.response?.available == true }) return
        val wide = overview
        val report = review.report
        val now = System.currentTimeMillis()
        val scan = liveScanEntity(review.passId, result.leaves, result.species, now, plantId)
        val done = withContext(NonCancellable + Dispatchers.IO) {
            store.save(scan, wide, result.photos, result.secondPhotos) { report.toJson() }
        }
        if (done) savedAt = now
        saved.value = if (done) SaveState.SAVED else SaveState.FAILED
    }

    /** Take the complete batch, or null for a check that failed for good. */
    internal fun merge(batch: LiveConfirmation?) {
        if (!review.awaiting) return
        failed = !review.merge(batch)
        publish()
    }

    fun clear() {
        scope.cancel()
        review.clear()
        overview = null
        species = null
        failure = null
        mutableResend.value = ResendState.NONE
        publish()
        stage.value = ReviewStage.CLOSED
    }

    private fun publish() {
        mutableData.value = review.result(plant(), checking = !failed)
    }

    private fun plant() = species?.let { LiveSpecies(it.scientificName, it.displayCommonName) }

    /** Who pays for the pass. Fixed by the first request, so that no retry charges a second identity. */
    private class Sender(val sessionId: String?)

    private companion object {
        val RETRY_WAITS_MS = listOf(1_000L, 2_000L, 4_000L, 8_000L)
        const val IDENTIFY_RETRIES = 2

        /** How long the page looks for a species after the leaves are done. */
        const val SPECIES_WAIT_MS = 30_000L

        /** Repeat [call] after each of [waits], or after the server's own wait, while it may be repeated. */
        suspend fun <T> retrying(waits: List<Long>, call: suspend () -> Result<T>): Result<T> {
            for (wait in waits) {
                val result = call()
                currentCoroutineContext().ensureActive()
                val failure = result.exceptionOrNull() as? LiveRetryException ?: return result
                delay(failure.retryAfterMs ?: wait)
            }
            return call().also { currentCoroutineContext().ensureActive() }
        }

        fun Throwable?.isGuestDenial() =
            (this is QuotaExhaustedException && guest) || (this is ProRequiredException && guest)
    }
}
