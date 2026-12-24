package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveScanLeaf
import java.util.UUID

/**
 * Main-thread review of one pass. [passId] is the pass's single operation id:
 * the confirmation batch, its retries and the identification all carry it, so
 * the server charges one live scan for the plant.
 */
internal class LiveReview(
    report: LiveSessionReport,
    private val candidates: LiveCandidates,
    private var overview: ByteArray? = null,
    val passId: String = UUID.randomUUID().toString(),
) {
    var report = report
        private set
    var frames = candidates.select()
        private set

    /** Answers by position in [frames]. While [awaiting] they may still be replaced. */
    private val responses = mutableMapOf<Int, AnalysisResponse>()
    private val confirmed = mutableSetOf<Int>()
    var awaiting = false
        private set
    var requested = false
        private set

    /** The whole batch is answered. Before that there is no plant verdict. */
    var complete = false
        private set

    val hasOverview get() = overview != null

    /** The wide frame for identification. It may be claimed only once. */
    fun takePlant(): ByteArray? = overview.also { overview = null }

    /** The certain answer for the leaf [id], once the whole batch is in. */
    fun answer(id: Int): AnalysisResponse? =
        if (complete) leaves().firstOrNull { it.id == id }?.row()?.takeIf { it.certain }?.answer else null

    fun begin(): List<LiveCandidate> {
        if (requested || frames.isEmpty()) return emptyList()
        requested = true
        awaiting = true
        return frames
    }

    /** One answer of a batch still being checked. A later one for the same [index] replaces it. */
    fun receive(index: Int, response: AnalysisResponse): Boolean {
        if (!awaiting || index !in frames.indices) return false
        responses[index] = response
        return true
    }

    /** A malformed, late or partial batch cannot shift one leaf's answer onto another. */
    fun merge(response: LiveConfirmation?): Boolean {
        if (!awaiting) return false
        awaiting = false
        if (response?.available != true || response.results.size != frames.size) return false
        response.results.forEachIndexed { index, analysis -> responses[index] = analysis }
        frames.forEachIndexed { index, frame ->
            if (frame.confirmedBy(responses.getValue(index))) confirmed += index
        }
        complete = true
        val audits = frames.filter { it.audit }.map { it.id }.toSet()
        val rechecked = frames.indices.filter { responses[it]?.family == "frontier" }.map { frames[it].id }.toSet()
        report = report.copy(
            frontierStatus = response.frontier?.status,
            tracks = report.tracks.map { local ->
                local.copy(
                    confirmedClass = answer(local.id)?.classKey,
                    audit = local.id in audits,
                    frontier = local.id in rechecked,
                )
            },
        )
        return true
    }

    /** The submitted leaves in order, each with its answers so far. */
    fun leaves(): List<LiveScanLeaf> = views().map { indexes ->
        val index = indexes.first()
        val frame = frames[index]
        val second = indexes.getOrNull(1)?.let { liveLeafView(frames[it].box, responses[it], isConfirmed(it)) }
        liveScanLeaf(frame.id, frame.box, responses[index], isConfirmed(index), frame.band, second)
    }

    /** What the result page shows right now. [checking] is false while the pass waits and no photo is being checked. */
    fun result(species: LiveSpecies?, checking: Boolean = true): LiveResultData {
        val views = views()
        return LiveResultData(
            leaves = leaves(),
            photos = views.map { photo(it.first()) },
            secondPhotos = views.map { indexes -> indexes.getOrNull(1)?.let(::photo) },
            pending = if (checking && (awaiting || !requested)) unanswered() else emptySet(),
            complete = complete,
            species = species,
        )
    }

    fun clear() {
        awaiting = false
        complete = false
        overview = null
        candidates.clear()
        responses.clear()
        confirmed.clear()
        frames = emptyList()
    }

    /** Positions in [frames] by leaf, its own photo before its second view. */
    private fun views(): List<List<Int>> =
        frames.indices.groupBy { frames[it].id }.values.map { indexes -> indexes.sortedBy { frames[it].view } }

    private fun unanswered() = frames.indices.filter { it !in responses }.map { frames[it].id }.toSet()

    private fun photo(index: Int): LivePhoto = frames[index].let { frame -> { frame.jpeg } }

    /** The track's ledger has the last word, but only once: it accepts one answer for a leaf. */
    private fun isConfirmed(index: Int) =
        if (complete) index in confirmed else responses[index]?.canConfirmLeaf(frames[index].box) == true

    /** A second view is not the ledger's own photo, so its answer stands on the photo alone. */
    private fun LiveCandidate.confirmedBy(analysis: AnalysisResponse) =
        if (primary) apply(analysis) else analysis.canConfirmLeaf(box)
}
