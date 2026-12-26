package com.plantdiseases.app.util.live

import android.os.Handler
import android.os.Looper
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.SpeciesCandidate
import com.plantdiseases.app.data.repository.LiveRetryException
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.ui.common.MeteredAccessUi
import com.plantdiseases.app.ui.common.refusedAGuest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Main-thread handoff. A stale activity cannot acquire or close another pass. */
internal object LiveSessionHolder {
    private const val HANDOFF_TIMEOUT_MS = 30_000L
    private var active: LiveResultSession? = null

    /** See [LiveResultSession] for the rest. */
    fun publish(review: LiveReview, owner: String?, plantId: Long? = null, sendsReport: Boolean = false) {
        require(review.report.covered)
        if (active?.review === review) return
        active?.clear()
        active = LiveResultSession(review, owner, plantId, sendsReport)
        // Android can silently suppress a launch as the camera moves into the background.
        // Capture only the ID. An attached session synchronously leaves WAITING in start().
        val id = review.passId
        Handler(Looper.getMainLooper()).postDelayed({
            find(id)?.takeIf { it.stage.value == ReviewStage.WAITING }?.let(::close)
        }, HANDOFF_TIMEOUT_MS)
    }

    fun find(passId: String?): LiveResultSession? = active?.takeIf { it.review.passId == passId }

    fun close(session: LiveResultSession) {
        if (active !== session) return
        active = null
        session.clear()
    }

    /**
     * Android took the page away and may bring it back. A check that is already paid for goes on
     * and ends in the saved scans. A saved scan needs nothing from memory any more.
     */
    fun leave(session: LiveResultSession) {
        session.watched = false
        if (session.saved.value == SaveState.SAVED && !session.stage.value.running) close(session)
    }
}

internal enum class ReviewStage {
    /** Handed over. No page has taken it yet. */
    WAITING,

    /** The photos are leaving the phone. */
    SENDING,

    /** The server has all photos. */
    CHECKING,

    /** Still no answer after the usual time. */
    CHECKING_LONG,

    /** The leaves are answered. The plant's name is still being looked up. */
    IDENTIFYING,

    /** Nothing is running. See [LiveResultSession.problem] for how it ended. */
    DONE,
    CLOSED,
    ;

    val running get() = this != DONE && this != CLOSED
    val answered get() = this == IDENTIFYING || this == DONE
}

/** Whether the finished check has reached the phone's own scan history. */
internal enum class SaveState { NONE, SAVED, FAILED }

/** One owner for in-flight work across configuration changes. Never holds a view or activity. */
internal class LiveResultSession(
    val review: LiveReview,
    /** The account session that ran the pass. A guest has none. */
    val owner: String?,
    /** The garden plant whose page started the scan. The saved scan belongs to it. */
    val plantId: Long? = null,
    /** An admin ran the pass, so its report goes to the server together with the saved scan. */
    private var sendsReport: Boolean = false,
) {
    private val scope = MainScope()
    private var batch = emptyList<LiveCandidate>()
    private var responses = emptyMap<Int, AnalysisResponse>()

    /** Fixed by the first request: for the server another one is another customer. */
    private var payer = owner?.let(::Payer)
    private var networkWatch: Job? = null
    val stage = MutableStateFlow(ReviewStage.WAITING)
    private val answeredLeaves = MutableStateFlow(0)
    private val offline = MutableStateFlow(false)

    /** How many leaves the server has answered. It also grows during the check, see [leaves]. */
    val answered: StateFlow<Int> = answeredLeaves.asStateFlow()

    /** The check ended without a network. It goes on by itself when that is back. */
    val waitingForNetwork: StateFlow<Boolean> = offline.asStateFlow()

    /** The share of the batch handed to the network. */
    val sent = MutableStateFlow(0f)
    val saved = MutableStateFlow(SaveState.NONE)
    var savedAt = 0L
        private set

    /** A page shows this session, or will after the rotation in progress. */
    var watched = true
    var limitShown = false
    var saveErrorShown = false
    var overview = review.takePlant()
        private set

    /** The leaves found on [overview], kept so that a rotation does not run the detector again. */
    var outlines: List<Box>? = null
    var problem: LiveProblem? = null
        private set
    var denial: Throwable? = null
        private set
    var species: SpeciesCandidate? = null
        private set

    /** Every leaf of the batch, with its answer as soon as there is one. */
    fun leaves() = review.frames.map { frame ->
        val response = responses[frame.id]
        val box = frame.boxAt(frame.leadOf(response))
        val confirmed = if (review.awaiting) {
            response?.canConfirmLeaf(box) == true
        } else {
            review.answer(frame.id) != null
        }
        liveScanLeaf(frame.id, box, response, confirmed, frame.band, sides = frame.photoCount - 1)
    }

    /** For each leaf the photo its answer is about, then the others. */
    fun photos(): List<List<() -> ByteArray>> = review.frames.map { frame ->
        val lead = frame.leadOf(responses[frame.id])
        val others = (0 until frame.photoCount).filter { it != lead }
        (listOf(lead) + others).map { index -> { frame.jpegAt(index) } }
    }

    /** The page has just learned that an admin is looking. The scan may be saved already. */
    fun sendReport(store: LiveScanStore) {
        if (sendsReport) return
        sendsReport = true
        if (saved.value == SaveState.SAVED) store.sendReport(review.passId)
    }

    fun start(repository: LiveScanRepository, store: LiveScanStore, locale: String) {
        if (stage.value != ReviewStage.WAITING) return
        batch = review.begin()
        if (batch.isEmpty()) {
            problem = LiveProblem.NO_PHOTOS
            stage.value = ReviewStage.DONE
            return
        }
        send(repository, store, locale)
    }

    /** The same batch under the same pass id. A refused guest may send it as the account signed in since. */
    fun resend(repository: LiveScanRepository, store: LiveScanStore, locale: String) {
        if (stage.value != ReviewStage.DONE) return
        when {
            denial?.refusedAGuest() == true -> payer = null
            problem?.canResend != true -> return
        }
        send(repository, store, locale)
    }

    private fun send(repository: LiveScanRepository, store: LiveScanStore, locale: String) {
        networkWatch?.cancel()
        offline.value = false
        problem = null
        denial = null
        limitShown = false
        sent.value = 0f
        stage.value = ReviewStage.SENDING
        scope.launch {
            problem = check(repository)
            // The plant's name alone is not worth a live scan, so a failed check ends here.
            if (problem == null) {
                stage.value = ReviewStage.IDENTIFYING
                // The answers are paid for. Closing the page during the lookup must not lose them.
                if (repository.isCurrent(owner)) save(store)
                identify(repository, locale)
                if (repository.isCurrent(owner)) saveSpecies(store)
            }
            stage.value = ReviewStage.DONE
            if (problem?.canResend == true) awaitNetwork(repository, store, locale)
            if (!watched) LiveSessionHolder.leave(this@LiveResultSession)
        }
    }

    /** The network that comes back sends the batch again. One that was there all along does not. */
    private fun awaitNetwork(repository: LiveScanRepository, store: LiveScanStore, locale: String) {
        networkWatch = scope.launch {
            repository.online.collect { online ->
                if (online && offline.value) resend(repository, store, locale) else offline.value = !online
            }
        }
    }

    private suspend fun check(repository: LiveScanRepository): LiveProblem? {
        // A refused token or a retry sends the photos again, and then the page says so again.
        val progress = scope.launch {
            sent.collectLatest { share ->
                stage.value = if (share < 1f) ReviewStage.SENDING else ReviewStage.CHECKING
                if (share >= 1f) {
                    delay(LONG_CHECK_MS)
                    stage.value = ReviewStage.CHECKING_LONG
                }
            }
        }
        val upload = withContext(Dispatchers.Default) { LiveUpload.of(batch) }
        val from = payer ?: Payer(repository.payer()).also { payer = it }
        val response = repeated(CHECK_WAITS_MS) {
            repository.confirm(upload.frames, review.passId, from.session, upload.views, ::receive) { sent.value = it }
                .also { if (sent.value >= 1f) from.uploaded = true }
        }
        progress.cancel()
        val error = response.exceptionOrNull()
        denial = error?.takeIf(MeteredAccessUi::handles)
        return when {
            error != null -> liveProblem(error, sent.value >= 1f, from.uploaded)
            // The server cannot check live photos right now. It did not read these.
            response.getOrNull()?.available != true -> LiveProblem.BUSY
            merge(response.getOrNull()) -> null
            else -> LiveProblem.FAILED
        }
    }

    private suspend fun receive(index: Int, answer: AnalysisResponse) {
        withContext(Dispatchers.Main.immediate) {
            batch.getOrNull(index)?.let { leaf ->
                responses = responses + (leaf.id to answer)
                answeredLeaves.value = responses.size
            }
        }
    }

    private suspend fun identify(repository: LiveScanRepository, locale: String) {
        val wide = overview ?: return
        val from = payer ?: return
        val response = repeated(IDENTIFY_WAITS_MS) {
            repository.identifyWholePlant(wide, review.passId, locale, from.session)
        }
        species = response.getOrNull()?.takeIf { it.available }?.results
            ?.filter { !it.scientificName.isNullOrBlank() && it.score in 0f..1f && it.score > 0f }
            ?.maxByOrNull { it.score }
    }

    /**
     * Runs once, as soon as the leaves are answered. Everything it needs is read before the
     * first suspension, and closing the page no longer cancels it from there on.
     */
    internal suspend fun save(store: LiveScanStore) {
        if (!stage.value.answered || saved.value == SaveState.SAVED) return
        if (responses.values.none { it.available }) return
        val leaves = leaves()
        val photos = photos()
        val wide = overview
        val plant = species?.let { LiveSpecies(it.scientificName, it.displayCommonName) }
        val report = review.report
        val now = System.currentTimeMillis()
        val done = withContext(NonCancellable + Dispatchers.IO) {
            store.save(
                liveScanEntity(review.passId, leaves, plant, now, plantId),
                wide,
                photos.map { it.first() },
                photos.map { it.drop(1) },
            ) { report.toJson() }
        }
        if (done && sendsReport) store.sendReport(review.passId)
        savedAt = now
        saved.value = if (done) SaveState.SAVED else SaveState.FAILED
    }

    private suspend fun saveSpecies(store: LiveScanStore) {
        val plant = species ?: return
        if (saved.value != SaveState.SAVED) return
        withContext(NonCancellable) {
            store.setSpecies(review.passId, plant.scientificName, plant.displayCommonName)
        }
    }

    /** Retain rejected answers only after LiveReview validates batch shape and ordering. */
    internal fun merge(batch: LiveConfirmation?): Boolean {
        if (!review.awaiting || !review.merge(batch) || batch == null) return false
        responses = review.frames.zip(batch.results).associate { (frame, response) -> frame.id to response }
        answeredLeaves.value = responses.size
        return true
    }

    fun clear() {
        scope.cancel()
        review.clear()
        batch = emptyList()
        responses = emptyMap()
        overview = null
        outlines = null
        species = null
        denial = null
        stage.value = ReviewStage.CLOSED
    }

    /** The account session that pays for the pass, or a guest without one. */
    private class Payer(val session: String?) {
        /** The whole batch left the phone once. The server may have charged it, whatever the next attempts do. */
        var uploaded = false
    }

    private companion object {
        /** With three photos of each leaf the server usually answers within half a minute, or a little more. */
        const val LONG_CHECK_MS = 50_000L
        val CHECK_WAITS_MS = listOf(1_000L, 2_000L, 4_000L, 8_000L)

        /** The name of the plant is worth less waiting. */
        val IDENTIFY_WAITS_MS = CHECK_WAITS_MS.take(2)

        /** Repeats [call] after each of [waits], or after the server's own wait, while its failure may pass. */
        suspend fun <T> repeated(waits: List<Long>, call: suspend () -> Result<T>): Result<T> {
            for (wait in waits) {
                val result = call()
                currentCoroutineContext().ensureActive()
                val error = result.exceptionOrNull()?.takeIf { it.passesByItself } ?: return result
                delay((error as? LiveRetryException)?.retryAfterMs ?: wait)
            }
            return call().also { currentCoroutineContext().ensureActive() }
        }
    }
}
