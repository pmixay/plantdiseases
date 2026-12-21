package com.plantdiseases.app.util.live

import android.os.Handler
import android.os.Looper
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.SpeciesCandidate
import com.plantdiseases.app.data.repository.LiveScanRepository
import com.plantdiseases.app.ui.common.MeteredAccessUi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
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

internal enum class ReviewStage { SENDING, CHECKING, IDENTIFYING, DONE, CLOSED }

/** One owner for in-flight work across configuration changes. Never holds a view or activity. */
internal class LiveResultSession(val review: LiveReview, val owner: String) {
    private val scope = MainScope()
    private var responses = emptyMap<Int, AnalysisResponse>()
    val stage = MutableStateFlow(ReviewStage.SENDING)
    var limitShown = false
    var overview = review.takePlant()
        private set
    var failed = false
        private set
    var denial: Throwable? = null
        private set
    var species: SpeciesCandidate? = null
        private set

    fun rows() = review.frames.map { frame ->
        LiveLeafRow(frame.id, responses[frame.id], review.answer(frame.id) != null, frame.box)
    }

    fun start(repository: LiveScanRepository, locale: String) {
        if (stage.value != ReviewStage.SENDING) return
        val batch = review.begin()
        stage.value = ReviewStage.CHECKING
        scope.launch {
            if (batch.isNotEmpty()) {
                val frames = withContext(Dispatchers.Default) { batch.map { it.jpeg } }
                val response = repository.confirm(frames, review.passId, owner)
                ensureActive()
                denial = response.exceptionOrNull()?.takeIf(MeteredAccessUi::handles)
                merge(response.getOrNull())
            }
            val wide = overview
            if (wide != null && denial == null) {
                stage.value = ReviewStage.IDENTIFYING
                val response = repository.identifyWholePlant(wide, review.passId, locale, owner)
                ensureActive()
                denial = response.exceptionOrNull()?.takeIf(MeteredAccessUi::handles)
                species = response.getOrNull()?.takeIf { it.available }?.results
                    ?.filter { !it.scientificName.isNullOrBlank() && it.score in 0f..1f && it.score > 0f }
                    ?.maxByOrNull { it.score }
            }
            stage.value = ReviewStage.DONE
        }
    }

    /** Retain rejected answers only after LiveReview validates batch shape and ordering. */
    internal fun merge(batch: LiveConfirmation?) {
        if (!review.awaiting) return
        failed = !review.merge(batch)
        if (!failed && batch != null) {
            responses = review.frames.zip(batch.results).associate { (frame, response) -> frame.id to response }
        }
    }

    fun clear() {
        scope.cancel()
        review.clear()
        responses = emptyMap()
        overview = null
        species = null
        denial = null
        stage.value = ReviewStage.CLOSED
    }
}
