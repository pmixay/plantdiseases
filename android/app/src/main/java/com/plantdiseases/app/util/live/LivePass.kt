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
    val locked: Boolean = false,
    val captured: Boolean = false,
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
    val lockedId: Int? = null,
    val justCaptured: Boolean = false,
) {
    val ready get() = Guidance.shouldStop(finishedLeaves, target, flagged, leaves.isNotEmpty())
    val pending get() = maxOf(target - finishedLeaves, flagged)

    fun progressFraction(coverage: Float?) = Guidance.progressFraction(finishedLeaves, target, coverage, ready)
}

/** An upright JPEG of one leaf, with the leaf's box normalized to that photo. */
internal class LeafPhoto(val jpeg: ByteArray, val box: Box)

/**
 * One instance per pass, confined to the camera executor until [finish]. [crop] photographs one
 * leaf from the frame being observed. Without it, leaves share the whole encoded frame.
 */
internal class LivePass(private val crop: ((Box) -> LeafPhoto?)? = null) {
    private class ActiveLeaf {
        val ledger = EvidenceLedger()
        var lastSeen = 0L
        var attempted: Long? = null
        var quality: Quality? = null
        var hint = Hint.KEEP_GOING
        var captured = false
        var firstVoteAt = 0L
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
    private var lockedId: Int? = null
    private val histogram = IntArray(EvidenceLedger.MAX_VIEWS + 1)
    val trackerTiming = TimingSamples()

    fun lock(id: Int?) {
        lockedId = id?.takeIf { it in active }
    }

    fun snapshot(metrics: LiveSessionReport) = metrics.copy(totalTracks = reports.size, viewsPerTrack = histogram.toList())

    /** Inspect two observed leaves per frame. Lazily encode the whole frame at most once, for the wide photo. */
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
        val trackerStart = android.os.SystemClock.elapsedRealtimeNanos()
        val tracks = tracker.update(detections, timestampMs, depth, lockedId)
        trackerTiming.addNanos(android.os.SystemClock.elapsedRealtimeNanos() - trackerStart)
        active.keys.retainAll(tracker.activeIds)
        lockedId = lockedId?.takeIf { it in active }
        plan.update(timestampMs, tracks.size, spread.size)
        val sampling = spread.takeIf { plan.type == ScanType.SAMPLE }
        val regions = sampling?.regions(tracks, sector).orEmpty()
        val options = tracks.map { track ->
            val leaf = active.getOrPut(track.id) {
                reports[track.id] = LiveTrackReport(track.id, 0, emptyMap(), LeafState.SCANNING)
                histogram[0]++
                ActiveLeaf()
            }
            leaf.lastSeen = timestampMs
            val locked = lockedId == track.id
            val region = regions[track.id]
            val awaitingCredit = region != null &&
                !spread.contains(track.id) &&
                spread.remaining(region) > 0 &&
                spread.available(timestampMs, sector) > 0
            InspectionOption(
                track,
                leaf.ledger.verdict,
                region,
                leaf.quality,
                leaf.attempted,
                locked = locked,
                needsCapture = locked && (!leaf.captured || awaitingCredit),
                needsCredit = awaitingCredit,
            )
        }
        val slots = InspectionSlots.choose(options, timestampMs, sampling, sector)
        val frame = lazy(LazyThreadSafetyMode.NONE) { encode()?.takeIf { it.size in 1..MAX_JPEG_BYTES } }
        var hint = Guidance.hint(tracks.size)
        var justCaptured = false
        for (slot in slots) {
            val id = slot.track.id
            val captured = record(slot, inspect(slot.track), timestampMs, tracks, detections.size == 1, frame)
            if (captured) justCaptured = true
            if (slot.locked || (hint == Hint.KEEP_GOING && !slots.first().locked)) hint = active.getValue(id).hint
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
                sampled = sampling?.contains(track.id) == true,
                finished = vote.finished,
                hint = if (checking) leaf.hint else null,
                primary = slots.firstOrNull()?.track?.id == track.id,
                locked = track.id == lockedId,
                captured = leaf.captured,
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
        return LiveFrame(visible, hint, plan.target, checked, flagged, plan.type, lockedId, justCaptured)
    }

    /** A capture can earn sample credit before the independent views settle the verdict. */
    private fun record(
        slot: InspectionOption,
        observation: LeafObservation,
        timestampMs: Long,
        tracks: List<LeafTrack>,
        isolated: Boolean,
        frame: Lazy<ByteArray?>,
    ): Boolean {
        val track = slot.track
        val photo = lazy(LazyThreadSafetyMode.NONE) {
            if (crop == null) frame.value?.let { LeafPhoto(it, track.box) } else crop.invoke(track.box)
        }
        val region = slot.region
        val leaf = active.getValue(track.id)
        leaf.attempted = timestampMs
        leaf.quality = observation.quality
        val ledger = leaf.ledger
        val box = track.box
        val complete = box.left > 0f && box.right < 1f && box.top > 0f && box.bottom < 1f
        val capture = slot.needsCapture && complete
        val previousViews = ledger.verdict.independentViews
        val vote = ledger.observe(
            timestampMs,
            observation.probabilities,
            observation.quality,
            observation.abstained,
            observation.appearance,
            observation.pose,
            isolated = isolated,
            capture = capture && !leaf.captured,
            photoOnly = slot.verdict.finished,
            complete = complete,
            canStorePhoto = { (complete || (!slot.locked && !leaf.captured)) && photo.value != null },
        )
        histogram[previousViews]--
        histogram[vote.independentViews]++
        if (previousViews == 0 && vote.independentViews == 1) leaf.firstVoteAt = timestampMs
        val stored = vote.bestTimestampMs == timestampMs
        // A fresh usable view can earn credit without replacing a better JPEG.
        val accepted = ledger.lastAcceptedMs == timestampMs
        val capturedView = capture && accepted && photo.value != null
        val justCaptured = capturedView && !leaf.captured
        if (capturedView) {
            leaf.captured = true
            if (!stored) candidates.markChosen(track.id)
        }
        val credit = if (slot.locked) capturedView else vote.finished && accepted
        if (credit && region != null && spread.credit(track.id, region, timestampMs)) {
            candidates.markSample(track.id, region)
        }
        if (stored) {
            val best = checkNotNull(photo.value)
            candidates.offer(
                track.id,
                ledger,
                timestampMs,
                best.box,
                best.jpeg,
                selected = leaf.captured,
                ownPhoto = crop != null,
            )
            considerOverview(tracks, observation.quality, frame)
        }
        reports[track.id] = LiveTrackReport(track.id, vote.independentViews, vote.probabilities, vote.state)
        leaf.hint = when {
            slot.needsCapture && !complete -> Hint.FIT_LEAF
            slot.locked && leaf.captured && slot.region != null && !spread.contains(track.id) -> spread.hint(slot.region.sector)
            else -> Guidance.hint(tracks.size, observation.quality, vote, timestampMs - leaf.firstVoteAt)
        }
        return justCaptured
    }

    private fun considerOverview(tracks: List<LeafTrack>, quality: Quality, frame: Lazy<ByteArray?>) {
        val whole = tracks.count {
            val box = it.box
            box.left > 0.02f && box.right < 0.98f && box.top > 0.02f && box.bottom < 0.98f
        }
        val rank = whole + quality.weight * 0.5f
        if (rank > overviewRank) {
            val bytes = frame.value ?: return
            overviewRank = rank
            overview = bytes.copyOf()
        }
    }

    /** Freeze the phone decisions before any asynchronous server result can arrive. */
    fun finish(metrics: LiveSessionReport): LiveReview {
        check(!finished)
        finished = true
        val report = snapshot(metrics).copy(
            tracks = reports.values.toList(),
            completed = true,
            scanType = plan.type,
            sampleTarget = plan.target.takeIf { plan.type == ScanType.SAMPLE },
        )
        return LiveReview(report, candidates, overview).also { overview = null }
    }

    private companion object {
        const val MAX_JPEG_BYTES = 1_048_576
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
