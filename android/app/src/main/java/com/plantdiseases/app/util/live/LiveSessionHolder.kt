package com.plantdiseases.app.util.live

import android.os.Handler
import android.os.Looper
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.SpeciesCandidate
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.data.repository.LiveScanStore
import com.plantdiseases.app.ui.common.MeteredAccessUi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Main-thread handoff. A stale activity cannot acquire or close another pass. */
internal object LiveSessionHolder {
    private const val HANDOFF_TIMEOUT_MS = 30_000L
    private var active: LiveResultSession? = null

    fun publish(review: LiveReview, owner: String) {
        require(review.report.covered)
        if (active?.review === review) return
        active?.clear()
        active = LiveResultSession(review, owner)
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
internal class LiveResultSession(val review: LiveReview, val owner: String) {
    private val scope = MainScope()
    private var batch = emptyList<LiveCandidate>()
    private var responses = emptyMap<Int, AnalysisResponse>()
    val stage = MutableStateFlow(ReviewStage.WAITING)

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

    fun leaves() = review.frames.map { frame ->
        liveScanLeaf(frame.id, frame.box, responses[frame.id], review.answer(frame.id) != null)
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

    /** The same batch under the same pass id, only where the server cannot have taken it before. */
    fun resend(repository: LiveScanRepository, store: LiveScanStore, locale: String) {
        if (stage.value != ReviewStage.DONE || problem?.canResend != true) return
        send(repository, store, locale)
    }

    private fun send(repository: LiveScanRepository, store: LiveScanStore, locale: String) {
        problem = null
        denial = null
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
            if (!watched) LiveSessionHolder.leave(this@LiveResultSession)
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
        val frames = withContext(Dispatchers.Default) { batch.map { it.jpeg } }
        val response = repository.confirm(frames, review.passId, owner) { sent.value = it }
        progress.cancel()
        currentCoroutineContext().ensureActive()
        val error = response.exceptionOrNull()
        denial = error?.takeIf(MeteredAccessUi::handles)
        return when {
            error != null -> liveProblem(error, sent.value >= 1f)
            // The server cannot check live photos right now. It did not read these.
            response.getOrNull()?.available != true -> LiveProblem.BUSY
            merge(response.getOrNull()) -> null
            else -> LiveProblem.FAILED
        }
    }

    private suspend fun identify(repository: LiveScanRepository, locale: String) {
        val wide = overview ?: return
        val response = repository.identifyWholePlant(wide, review.passId, locale, owner)
        currentCoroutineContext().ensureActive()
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
        val photos = review.frames.map { frame -> { frame.jpeg } }
        val wide = overview
        val plant = species?.let { LiveSpecies(it.scientificName, it.displayCommonName) }
        val report = review.report
        val now = System.currentTimeMillis()
        val done = withContext(NonCancellable + Dispatchers.IO) {
            store.save(liveScanEntity(review.passId, leaves, plant, now), wide, photos) { report.toJson() }
        }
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

    private companion object {
        /** The server usually answers within half a minute. */
        const val LONG_CHECK_MS = 35_000L
    }
}
