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

internal data class VisibleLeaf(
    val id: Int,
    val box: Box,
    val state: LeafState,
    val checking: Boolean = false,
    val sampled: Boolean = false,
    val finished: Boolean = sampled || state == LeafState.HEALTHY,
    val hint: Hint? = null,
    val primary: Boolean = false,
) {
    val flagged get() = !finished && (state == LeafState.UNSURE || state == LeafState.DISEASED)
}

internal data class LiveFrame(
    val leaves: List<VisibleLeaf>,
    val hint: Hint,
    val target: Int,
    val finishedLeaves: Int,
    val flagged: Int = 0,
    val scanType: ScanType = ScanType.LEAF_BY_LEAF,
) {
    val ready get() = Guidance.shouldStop(finishedLeaves, target, flagged, leaves.isNotEmpty())
    val pending get() = maxOf(target - finishedLeaves, flagged)

    fun progressFraction(coverage: Float?) = Guidance.progressFraction(finishedLeaves, target, coverage, ready)
}

/** One instance per pass, confined to the camera executor until [finish]. */
internal class LivePass {
    private class ActiveLeaf {
        val ledger = EvidenceLedger()
        var lastSeen = 0L
        var attempted: Long? = null
        var quality: Quality? = null
        var hint = Hint.KEEP_GOING
    }

    private val tracker = LeafTracker()
    private val candidates = LiveCandidates()
    private val active = mutableMapOf<Int, ActiveLeaf>()
    private val reports = mutableMapOf<Int, LiveTrackReport>()
    private val plan = ScanPlan()
    private val spread = SampleSpread()
    private var overview: ByteArray? = null
    private var overviewRank = 0f
    private var finished = false

    /** Inspect two observed leaves per frame. Lazily encode the whole frame at most once. */
    fun observe(
        detections: List<LeafDetection>,
        timestampMs: Long,
        inspect: (LeafTrack) -> LeafObservation,
        encode: () -> ByteArray?,
    ): LiveFrame = observe(detections, timestampMs, null, null, inspect, encode)

    fun observe(
        detections: List<LeafDetection>,
        timestampMs: Long,
        depth: ArDepthSnapshot?,
        sector: Int?,
        inspect: (LeafTrack) -> LeafObservation,
        encode: () -> ByteArray?,
    ): LiveFrame {
        check(!finished)
        val tracks = tracker.update(detections, timestampMs, depth)
        active.keys.retainAll(tracker.activeIds)
        plan.update(timestampMs, tracks.size, spread.size)
        val sampling = spread.takeIf { plan.type == ScanType.SAMPLE }
        val regions = sampling?.regions(tracks, sector)
        val options = tracks.map { track ->
            val leaf = active.getOrPut(track.id) {
                reports[track.id] = LiveTrackReport(track.id, 0, emptyMap(), LeafState.SCANNING)
                ActiveLeaf()
            }
            leaf.lastSeen = timestampMs
            InspectionOption(track, leaf.ledger.verdict, regions?.get(track.id), leaf.quality, leaf.attempted)
        }
        val slots = InspectionSlots.choose(options, timestampMs, sampling, sector)
        val jpeg by lazy(LazyThreadSafetyMode.NONE) { encode() }
        var hint = Guidance.hint(tracks.size)
        for (slot in slots) {
            val track = slot.track
            val observation = inspect(track)
            val leaf = active.getValue(track.id)
            leaf.attempted = timestampMs
            leaf.quality = observation.quality
            val ledger = leaf.ledger
            val vote = ledger.observe(
                timestampMs,
                observation.probabilities,
                observation.quality,
                observation.abstained,
                observation.appearance,
                observation.pose,
                isolated = detections.size == 1,
            )
            val region = slot.region
            if (vote.finished && region != null && spread.credit(track.id, region, timestampMs)) {
                candidates.markSample(track.id, region)
            }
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
            leaf.hint = Guidance.hint(tracks.size, observation.quality, vote)
            if (hint == Hint.KEEP_GOING) hint = leaf.hint
        }
        val visible = tracks.map { track ->
            val leaf = active.getValue(track.id)
            val vote = leaf.ledger.verdict
            val checking = slots.any { it.track.id == track.id }
            VisibleLeaf(
                track.id,
                track.box,
                vote.state,
                checking = checking,
                sampled = spread.contains(track.id),
                finished = vote.finished,
                hint = if (checking) leaf.hint else null,
                primary = slots.firstOrNull()?.track?.id == track.id,
            )
        }
        // A single missed tile must not trigger an upload. Depth can keep an ID alive
        // for longer, but only the first second of absence blocks completion.
        val flagged = active.values.count {
            val vote = it.ledger.verdict
            vote.flagged && !vote.finished && timestampMs - it.lastSeen < LeafTracker.IMAGE_TTL_MS
        }
        val checked = sampling?.size ?: tracks.count { active.getValue(it.id).ledger.verdict.finished }
        if (hint == Hint.KEEP_GOING && flagged == 0) {
            hint = when {
                sampling != null -> sampling.hint(sector)
                checked == tracks.size && checked < plan.target -> Hint.SHOW_MORE
                else -> hint
            }
        }
        return LiveFrame(visible, hint, plan.target, checked, flagged, plan.type)
    }

    /** Freeze the phone decisions before any asynchronous server result can arrive. */
    fun finish(metrics: LiveSessionReport): LiveReview {
        check(!finished)
        finished = true
        val report = metrics.copy(
            totalTracks = reports.size,
            tracks = reports.values.toList(),
            completed = true,
            scanType = plan.type,
            sampleTarget = plan.target.takeIf { plan.type == ScanType.SAMPLE },
        )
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
