package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation

/** A crop from one observed leaf. Missing classifier and rejected votes are distinct from healthy. */
internal data class LeafObservation(
    val quality: Quality,
    val probabilities: Map<String, Float> = emptyMap(),
    val abstained: Boolean = true,
    val appearance: Long? = null,
    val pose: LeafPose? = null,
)

internal data class VisibleLeaf(val id: Int, val box: Box, val state: LeafState)

internal data class LiveFrame(val leaves: List<VisibleLeaf>, val hint: Hint, val ready: Boolean)

/** One instance per pass, confined to the camera executor until [finish]. */
internal class LivePass {
    private val tracker = LeafTracker()
    private val candidates = LiveCandidates()
    private val active = mutableMapOf<Int, EvidenceLedger>()
    private val reports = mutableMapOf<Int, LiveTrackReport>()
    private var overview: ByteArray? = null
    private var overviewRank = 0f
    private var cursor = 0
    private var finished = false

    /** Inspect two observed leaves per frame. Lazily encode the whole frame at most once. */
    fun observe(
        detections: List<LeafDetection>,
        timestampMs: Long,
        inspect: (LeafTrack) -> LeafObservation,
        encode: () -> ByteArray?,
    ): LiveFrame = observe(detections, timestampMs, null, inspect, encode)

    fun observe(
        detections: List<LeafDetection>,
        timestampMs: Long,
        depth: ArDepthSnapshot?,
        inspect: (LeafTrack) -> LeafObservation,
        encode: () -> ByteArray?,
    ): LiveFrame {
        check(!finished)
        val tracks = tracker.update(detections, timestampMs, depth)
        active.keys.retainAll(tracker.activeIds)
        tracks.forEach { track ->
            active.getOrPut(track.id) { EvidenceLedger() }
            reports.putIfAbsent(track.id, LiveTrackReport(track.id, 0, emptyMap(), LeafState.SCANNING))
        }
        val jpeg by lazy(LazyThreadSafetyMode.NONE) { encode() }
        var hint = Guidance.hint(tracks.size)
        val pending = tracks.filterNot { active.getValue(it.id).verdict.finished }
        repeat(minOf(pending.size, 2)) {
            val track = pending[cursor++ % pending.size]
            val observation = inspect(track)
            val ledger = active.getValue(track.id)
            val vote = ledger.observe(
                timestampMs,
                observation.probabilities,
                observation.quality,
                observation.abstained,
                observation.appearance,
                observation.pose,
                isolated = detections.size == 1,
            )
            if (vote.bestTimestampMs == timestampMs) {
                jpeg?.let { bytes ->
                    candidates.offer(track.id, ledger, timestampMs, track.box, bytes)
                    // Reuse a quality-approved frame. Prefer wide views with several complete leaves.
                    val whole = tracks.count {
                        val box = it.box
                        box.left > 0.02f && box.right < 0.98f && box.top > 0.02f && box.bottom < 0.98f
                    }
                    val rank = whole + observation.quality.weight * 0.5f
                    if (rank > overviewRank && bytes.size in 1..1_048_576) {
                        overviewRank = rank
                        overview = bytes.copyOf()
                    }
                }
            }
            reports[track.id] = LiveTrackReport(track.id, vote.independentViews, vote.probabilities, vote.state)
            if (hint == Hint.KEEP_GOING) hint = Guidance.hint(tracks.size, observation.quality, vote)
        }
        val visible = tracks.map { VisibleLeaf(it.id, it.box, active.getValue(it.id).verdict.state) }
        return LiveFrame(
            visible,
            hint,
            tracks.isNotEmpty() && Guidance.shouldStop(0L, active.values.map { it.verdict }),
        )
    }

    /** Freeze the phone decisions before any asynchronous server result can arrive. */
    fun finish(metrics: LiveSessionReport): LiveReview {
        check(!finished)
        finished = true
        val report = metrics.copy(totalTracks = reports.size, tracks = reports.values.toList(), completed = true)
        return LiveReview(report, candidates, overview).also { overview = null }
    }
}

/** Main-thread review. Only an explicit user action can claim a single confirmation batch. */
internal class LiveReview(
    report: LiveSessionReport,
    private val candidates: LiveCandidates,
    private var overview: ByteArray? = null,
) {
    var report = report
        private set
    var frames = candidates.select()
        private set
    private val accepted = mutableMapOf<Int, AnalysisResponse>()
    private var awaiting = false
    var requested = false
        private set

    val hasOverview get() = overview != null

    fun previewPlant(): ByteArray? = overview?.copyOf()

    /** Separate opt-in from Gamma. The displayed bytes must match and may be claimed only once. */
    fun takePlant(preview: ByteArray): ByteArray? {
        val image = overview ?: return null
        if (!image.contentEquals(preview)) return null
        overview = null
        return image
    }

    fun answer(id: Int) = accepted[id]

    fun begin(): List<LiveCandidate> {
        if (requested || frames.isEmpty()) return emptyList()
        requested = true
        awaiting = true
        return frames
    }

    /** A malformed, late or partial batch cannot shift one leaf's answer onto another. */
    fun merge(response: LiveConfirmation?): Boolean {
        if (!awaiting) return false
        awaiting = false
        if (response?.available != true || response.results.size != frames.size) return false
        val audits = mutableSetOf<Int>()
        frames.zip(response.results).forEach { (frame, analysis) ->
            if (frame.audit) audits += frame.id
            if (frame.apply(analysis)) accepted[frame.id] = analysis
        }
        report = report.copy(
            tracks = report.tracks.map { local ->
                local.copy(confirmedClass = accepted[local.id]?.classKey, audit = local.id in audits)
            },
        )
        return true
    }

    fun clear() {
        awaiting = false
        overview = null
        candidates.clear()
        accepted.clear()
        frames = emptyList()
    }
}
