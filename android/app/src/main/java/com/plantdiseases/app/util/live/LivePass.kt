package com.plantdiseases.app.util.live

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
    /** Checked well enough for this pass. It says nothing about health: only [state] does. */
    val settled: Boolean = sampled || state == LeafState.HEALTHY,
    val hint: Hint? = null,
    val primary: Boolean = false,
    val locked: Boolean = false,
    val captured: Boolean = false,
    /** Every look failed for a while: too small, blurred or no leaf at all. The pass does not wait for it. */
    val skipped: Boolean = false,
) {
    val flagged get() = !settled && (state == LeafState.UNSURE || state == LeafState.DISEASED)
}

/** Where a settled leaf with a known place in space lies in this frame, also when no box was found for it. */
internal data class LeafMark(val x: Float, val y: Float, val id: Int = 0)

internal data class LiveFrame(
    val leaves: List<VisibleLeaf>,
    val hint: Hint,
    val target: Int,
    val finishedLeaves: Int,
    val flagged: Int = 0,
    val scanType: ScanType = ScanType.LEAF_BY_LEAF,
    val lockedId: Int? = null,
    val justCaptured: Boolean = false,
    /** Leaves with a photo to send. */
    val photos: Int = 0,
    /** Distinct camera directions around the plant. Null without AR. */
    val angles: Int? = null,
    val marks: List<LeafMark> = emptyList(),
    /** Set on the frame that ends the pass. */
    val endReason: EndReason? = null,
) {
    /** Every wanted leaf is settled, no suspicion is open and an AR walk saw enough directions. */
    val covered: Boolean
        get() = leaves.isNotEmpty() &&
            target > 0 &&
            finishedLeaves >= target &&
            flagged == 0 &&
            (angles == null || angles >= LiveTuning.AR_MIN_ANGLES) &&
            (scanType == ScanType.SAMPLE || leaves.all { it.settled || it.skipped })
    val progress get() = Guidance.progress(finishedLeaves, target, angles, covered)
}

/** An upright JPEG of one leaf, with the leaf's box normalized to that photo and its sides in pixels. */
internal class LeafPhoto(val jpeg: ByteArray, val box: Box, val width: Int = 0, val height: Int = 0)

/**
 * One instance per pass, confined to the camera executor until [finish]. [crop] photographs one
 * leaf from the frame being observed. Without it, a leaf's photo is the whole encoded frame.
 */
internal class LivePass(
    private val temperature: Float = 1f,
    private val crop: ((Box) -> LeafPhoto?)? = null,
) {
    private class ActiveLeaf(temperature: Float) {
        val ledger = EvidenceLedger(temperature)
        var lastSeen = 0L
        var attempted: Long? = null
        var quality: Quality? = null
        var hint = Hint.KEEP_GOING
        var captured = false
        var photographed = false
        var rejected = false
        var skipped = false
        private var failures = 0
        private var firstFailure = 0L
        private var bandLeaves = 0

        /** Accepted looks a leaf needs, and the time they have to span. A suspicion needs more of both. */
        private val enoughLooks
            get() = ledger.looks >= if (ledger.verdict.flagged) LiveTuning.FLAG_LOOKS else LiveTuning.SETTLE_LOOKS
        private val enoughMs
            get() = if (ledger.verdict.flagged) LiveTuning.FLAG_MS else LiveTuning.SETTLE_MS

        fun settled(now: Long) =
            ledger.verdict.finished || (photographed && enoughLooks && now - ledger.firstAcceptedMs >= enoughMs)

        /** Time alone will settle it, or a second view would only add to it. Another photo then fits a spare place. */
        fun optional(now: Long): Boolean = when {
            skipped -> true
            settled(now) -> ledger.verdict.bestTimestampMs != null && ledger.alternateMs == null
            else -> photographed && enoughLooks
        }

        /** Bad light is no reason to give up on a leaf. The hint asks for a lamp instead. */
        fun looked(now: Long, accepted: Boolean, seen: Quality) {
            rejected = !accepted
            if (accepted) {
                skipped = false
            } else if (ledger.looks == 0 && Guidance.lightingHint(seen.exposure) == null) {
                if (failures++ == 0) firstFailure = now
                skipped = failures >= LiveTuning.SKIP_ATTEMPTS && now - firstFailure >= LiveTuning.SKIP_MS
            }
        }

        /** The place in the plant is best known from the update that showed the most leaves together. */
        fun placed(together: Int): Boolean {
            if (together < bandLeaves) return false
            bandLeaves = together
            return true
        }
    }

    private val tracker = LeafTracker()
    private val candidates = LiveCandidates()
    private val active = mutableMapOf<Int, ActiveLeaf>()
    private val reports = mutableMapOf<Int, LiveTrackReport>()
    private val plan = ScanPlan()
    private val spread = SampleSpread()
    private val bands = LeafBands()
    private val coverage = LiveCoverage()
    private val settledIds = mutableSetOf<Int>()
    private val skippedIds = mutableSetOf<Int>()
    private val angles = mutableSetOf<Int>()
    private val marks = mutableMapOf<Int, ArWorldPoint>()
    private var photographed = 0
    private var zoom = 1f
    private var overview: ByteArray? = null
    private var overviewRank = 0f
    private var finished = false
    private var lockedId: Int? = null
    private val histogram = IntArray(EvidenceLedger.MAX_VIEWS + 1)
    val trackerTiming = TimingSamples()

    /** Looks per update. An accelerated detector leaves time for one more. */
    var inspections = LiveTuning.INSPECTIONS

    /** A photo from before the tap already serves the tapped leaf. */
    fun lock(id: Int?) {
        lockedId = id?.takeIf { it in active }
        lockedId?.let(candidates::markChosen)
    }

    /** The camera zoomed by [ratio], so every leaf grew or shrank without being another one. */
    fun rescale(ratio: Float) {
        if (!ratio.isFinite() || ratio <= 0f) return
        tracker.rescale(ratio)
        zoom *= ratio
    }

    fun snapshot(metrics: LiveSessionReport) = metrics.copy(
        totalTracks = reports.size,
        skipped = skippedIds.size,
        viewsPerTrack = histogram.toList(),
        trackTemperature = temperature,
    )

    /** Look at a few leaves per frame. Lazily encode the whole frame at most once, for the wide photo. */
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
        for (track in tracks) {
            val leaf = active.getOrPut(track.id) {
                reports[track.id] = LiveTrackReport(track.id, 0, emptyMap(), LeafState.SCANNING)
                histogram[0]++
                ActiveLeaf(temperature)
            }
            leaf.lastSeen = timestampMs
        }
        val judged = tracks.filterNot { active.getValue(it.id).skipped }
        place(tracks, judged, timestampMs, sector != null)
        plan.update(timestampMs, judged.size, spread.size)
        val sampling = spread.takeIf { plan.type == ScanType.SAMPLE }
        val regions = sampling?.regions(judged, sector, bands).orEmpty()
        val options = tracks.map { option(it, regions[it.id], timestampMs, sector) }
        val slots = InspectionSlots.choose(options, timestampMs, sampling, sector, inspections)
        val frame = lazy(LazyThreadSafetyMode.NONE) { encode()?.takeIf { it.size in 1..UploadGuard.MAX_BYTES } }
        var hint = Guidance.hint(tracks.size)
        var justCaptured = false
        for (slot in slots) {
            val id = slot.track.id
            val captured = record(slot, inspect(slot.track), timestampMs, tracks, detections.size == 1, frame)
            if (captured) justCaptured = true
            val leaf = active.getValue(id)
            // The pass does not wait for a skipped leaf, so its trouble is no advice for the others.
            if (slot.locked || (hint == Hint.KEEP_GOING && !leaf.skipped && !slots.first().locked)) hint = leaf.hint
        }
        if (tracks.isNotEmpty() && tracks.all { active.getValue(it.id).skipped }) hint = trouble(tracks)
        if (sector != null && tracks.isNotEmpty()) angles.add(sector % ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS)
        for (track in tracks) note(track, timestampMs)
        val visible = tracks.map { visible(it, slots, sampling, timestampMs) }

        // A single missed tile must not end the pass or hold it back. Depth can keep an ID alive
        // for longer, but only the first second of absence counts.
        val recent = active.values.filter { timestampMs - it.lastSeen < LeafTracker.IMAGE_TTL_MS }
        val flagged = recent.count { it.ledger.verdict.flagged && !it.settled(timestampMs) }
        val settled = recent.count { it.settled(timestampMs) }
        val checked = sampling?.size ?: minOf(settled, plan.target)
        if (hint == Hint.KEEP_GOING && flagged == 0) {
            hint = when {
                sampling != null -> sampling.hint(sector)
                visible.all { it.settled || it.skipped } && checked < plan.target -> Hint.SHOW_MORE
                else -> hint
            }
        }
        val result = LiveFrame(
            visible,
            hint,
            plan.target,
            checked,
            flagged,
            plan.type,
            lockedId,
            justCaptured,
            photos = candidates.size,
            angles = if (sector == null) null else angles.size,
            marks = if (depth == null) emptyList() else project(depth),
        )
        val progress = photographed + settledIds.size + spread.size + angles.size
        val blocked = visible.any { it.locked && !it.captured && !active.getValue(it.id).ledger.hasCompletePhoto }
        return result.copy(endReason = coverage.update(timestampMs, result, progress, blocked))
    }

    /** Nothing in view can be judged. Keep saying why, also between two looks. */
    private fun trouble(tracks: List<LeafTrack>): Hint {
        val track = tracks.firstOrNull { it.id == lockedId } ?: tracks.maxBy { it.box.width * it.box.height }
        // Aqua refused a good crop, so this is no leaf.
        return active.getValue(track.id).hint.takeUnless { it == Hint.KEEP_GOING } ?: Hint.FIND_LEAVES
    }

    private fun option(track: LeafTrack, region: SampleRegion?, now: Long, sector: Int?): InspectionOption {
        val leaf = active.getValue(track.id)
        val locked = lockedId == track.id
        val awaitingCredit = region != null &&
            !spread.contains(track.id) &&
            spread.remaining(region) > 0 &&
            spread.available(now, sector) > 0
        return InspectionOption(
            track,
            leaf.ledger.verdict,
            region,
            leaf.quality,
            leaf.attempted,
            locked = locked,
            needsCapture = locked && (!leaf.captured || awaitingCredit),
            needsCredit = awaitingCredit && leaf.settled(now),
            settled = leaf.settled(now),
            rejected = leaf.rejected,
            optional = leaf.optional(now),
        )
    }

    private fun visible(
        track: LeafTrack,
        slots: List<InspectionOption>,
        sampling: SampleSpread?,
        now: Long,
    ): VisibleLeaf {
        val leaf = active.getValue(track.id)
        val checking = slots.any { it.track.id == track.id }
        return VisibleLeaf(
            track.id,
            track.box,
            leaf.ledger.verdict.state,
            checking = checking,
            sampled = sampling?.contains(track.id) == true,
            settled = leaf.settled(now),
            hint = if (checking) leaf.hint else null,
            primary = slots.firstOrNull()?.track?.id == track.id,
            locked = track.id == lockedId,
            captured = leaf.captured,
            skipped = leaf.skipped,
        )
    }

    /** Remember where in the plant each leaf sits, for the result page. */
    private fun place(tracks: List<LeafTrack>, judged: List<LeafTrack>, now: Long, ar: Boolean) {
        bands.update(judged, now, ar)
        for (track in tracks) {
            val band = bands.of(track) ?: continue
            if (active.getValue(track.id).placed(judged.size)) candidates.markBand(track.id, band)
        }
    }

    /** Pass-wide memory of a leaf. It outlives the track. */
    private fun note(track: LeafTrack, now: Long) {
        val leaf = active.getValue(track.id)
        if (leaf.skipped) skippedIds.add(track.id) else skippedIds.remove(track.id)
        if (!leaf.settled(now)) return
        settledIds.add(track.id)
        val point = track.world?.takeIf { track.stableDepth } ?: return
        // The same leaf can come back under a new ID. One place in space keeps one mark.
        marks.entries.removeAll { it.key != track.id && it.value.distanceTo(point) < MARK_SPACING_METERS }
        marks[track.id] = point
    }

    private fun project(depth: ArDepthSnapshot): List<LeafMark> = marks.mapNotNull { (id, point) ->
        val (x, y) = depth.project(point) ?: return@mapNotNull null
        if (x in 0f..1f && y in 0f..1f) LeafMark(x, y, id) else null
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
            val taken = if (crop == null) frame.value?.let { LeafPhoto(it, track.box) } else crop.invoke(track.box)
            taken?.takeIf { UploadGuard.accepts(it, observation.quality) }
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
        ledger.zoom = zoom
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
        // A fresh usable view can earn credit without replacing a better JPEG.
        val accepted = ledger.lastAcceptedMs == timestampMs
        val skipped = leaf.skipped
        leaf.looked(timestampMs, accepted, observation.quality)
        if (leaf.skipped && !skipped) plan.skipped()
        val stored = vote.bestTimestampMs == timestampMs || ledger.alternateMs == timestampMs
        val capturedView = capture && accepted && photo.value != null
        val justCaptured = capturedView && !leaf.captured
        if (capturedView) {
            leaf.captured = true
            if (!stored) candidates.markChosen(track.id)
        }
        if (stored && !leaf.photographed) {
            leaf.photographed = true
            photographed++
        }
        // Credit before the photo is ranked: a leaf of the sample must not lose its photo to the others.
        val settled = leaf.settled(timestampMs)
        val credit = vote.bestTimestampMs != null && if (slot.locked) capturedView else settled && accepted
        if (credit && region != null && spread.credit(track.id, region, timestampMs)) {
            candidates.markSample(track.id, region)
        }
        if (stored) {
            val taken = checkNotNull(photo.value)
            val selected = leaf.captured || slot.locked
            candidates.offer(track.id, ledger, timestampMs, taken.box, taken.jpeg, selected)
            considerOverview(tracks, observation.quality, frame)
        }
        reports[track.id] = LiveTrackReport(track.id, vote.independentViews, vote.probabilities, vote.state)
        leaf.hint = when {
            slot.needsCapture && !complete -> Hint.FIT_LEAF
            slot.locked && leaf.captured && slot.region != null && !spread.contains(track.id) -> spread.hint(slot.region.sector)
            else -> Guidance.hint(tracks.size, observation.quality, vote.takeUnless { settled }, timestampMs - ledger.firstAcceptedMs)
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
    fun finish(metrics: LiveSessionReport, reason: EndReason): LiveReview {
        check(!finished)
        finished = true
        val report = snapshot(metrics).copy(
            tracks = reports.values.toList(),
            completed = true,
            covered = reason == EndReason.COVERED,
            scanType = plan.type,
            sampleTarget = plan.target.takeIf { plan.type == ScanType.SAMPLE },
            endReason = reason.name.lowercase(),
        )
        return LiveReview(report, candidates, overview).also { overview = null }
    }

    private companion object {
        /** Two centres closer than this are one leaf. */
        const val MARK_SPACING_METERS = 0.025f
    }
}
