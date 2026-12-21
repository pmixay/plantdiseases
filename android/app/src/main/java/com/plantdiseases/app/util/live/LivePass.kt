package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.LiveConfirmation
import java.util.UUID

/** A crop from one observed leaf. Missing classifier and rejected votes are distinct from healthy. */
internal data class LeafObservation(
    val quality: Quality,
    val probabilities: Map<String, Float> = emptyMap(),
    val abstained: Boolean = true,
    val appearance: Long? = null,
    val pose: LeafPose? = null,
)

internal data class VisibleLeaf(val id: Int, val box: Box, val state: LeafState)

/** [pending] counts the leaves in view that still need another independent view. */
internal data class LiveFrame(
    val leaves: List<VisibleLeaf>,
    val hint: Hint,
    val ready: Boolean,
    val pending: Int = 0,
    val foundLeaves: Int = 0,
    val finishedLeaves: Int = 0,
)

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
            tracks.isNotEmpty() && Guidance.shouldStop(active.values.map { it.verdict }),
            active.values.count { !it.verdict.finished },
            reports.size,
            reports.values.count { it.state == LeafState.HEALTHY || it.views >= EvidenceLedger.MAX_VIEWS },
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

/**
 * Main-thread review of one pass. [passId] is the pass's single operation id:
 * the confirmation batch and the identification both carry it, so the server
 * charges one live scan for the plant. Each upload can be claimed only once.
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
    private val accepted = mutableMapOf<Int, AnalysisResponse>()
    var awaiting = false
        private set
    var requested = false
        private set

    val hasOverview get() = overview != null

    /** The wide frame for identification. It may be claimed only once. */
    fun takePlant(): ByteArray? = overview.also { overview = null }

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
        val second = mutableSetOf<Int>()
        frames.zip(response.results).forEach { (frame, analysis) ->
            if (frame.audit) audits += frame.id
            if (analysis.family == "frontier") second += frame.id
            if (frame.apply(analysis)) accepted[frame.id] = analysis
        }
        report = report.copy(
            frontierStatus = response.frontier?.status,
            tracks = report.tracks.map { local ->
                local.copy(
                    confirmedClass = accepted[local.id]?.classKey,
                    audit = local.id in audits,
                    frontier = local.id in second,
                )
            },
        )
        return true
    }

    /** The pass reached full coverage, so its uploads may be sent. */
    fun markCovered() {
        report = report.copy(covered = true)
    }

    fun clear() {
        awaiting = false
        overview = null
        candidates.clear()
        accepted.clear()
        frames = emptyList()
    }
}
