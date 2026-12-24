package com.plantdiseases.app.util.live

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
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

/** One leaf on screen. [box] is where the leaf was at [seenMs]. [BoxMotion] moves it from there. */
internal data class VisibleLeaf(
    val id: Int,
    val box: Box,
    val seenMs: Long,
    val world: ArWorldPoint? = null,
    val checking: Boolean = false,
    val collected: Boolean = false,
    /** For ranking and the admin report only. It is never drawn. */
    val suspicious: Boolean = false,
    val hint: Hint? = null,
    /** The leaf the instruction on screen is about. */
    val primary: Boolean = false,
    val locked: Boolean = false,
    /** Missed by this update and moved here by the camera motion. */
    val held: Boolean = false,
    /** The result page only: the outline of a leaf the server judged. */
    val state: LeafState = LeafState.SCANNING,
) {
    /** A leaf on a finished photo, where nothing moves. */
    constructor(id: Int, box: Box, state: LeafState) : this(id, box, 0L, state = state)
}

/** A collected leaf, with its photo made small for the row of places. */
internal class CollectedLeaf(
    val id: Int,
    val thumbnail: Bitmap?,
    /** The phone could not judge this leaf. The server decides. */
    val unclear: Boolean,
)

internal data class LiveFrame(
    val leaves: List<VisibleLeaf>,
    val timestampMs: Long,
    val hint: Hint,
    /** How many leaves the pass waits for, at most eight. */
    val goal: Int,
    val collected: List<CollectedLeaf> = emptyList(),
    /** The pass is done and nothing more is collected. It stays true once set. */
    val complete: Boolean = false,
    /** The last leaf collected in this update. A still can add several, see [collected]. */
    val newlyCollected: Int? = null,
    val lockedId: Int? = null,
    /** Several leaves are too small in the video. One full-resolution photo would show them. */
    val wantsStill: Boolean = false,
)

/** An upright JPEG of one leaf, with the leaf's box normalized to that photo. */
internal class LeafPhoto(val jpeg: ByteArray, val box: Box, val width: Int, val height: Int) {
    /** One photo the server would not take costs the pass all of its answers. */
    val usable
        get() = box.valid &&
            jpeg.size in 1..LiveCandidates.MAX_PHOTO_BYTES &&
            width in 1..LiveCandidates.MAX_PHOTO_SIDE &&
            height in 1..LiveCandidates.MAX_PHOTO_SIDE
}

/**
 * One instance per pass, confined to one worker until [finish]. [photograph] cuts one leaf out of
 * the image being observed. The vote, the box and the photo of a look always share that image.
 */
internal class LivePass(
    private val ar: Boolean = false,
    /** See [EvidenceLedger]. */
    private val trackTemperature: Float = 1f,
    private val photograph: (Box) -> LeafPhoto?,
) {
    /** [id] is the first track id of the leaf. It names the leaf in the report and in the upload. */
    private class ActiveLeaf(val id: Int, trackTemperature: Float) {
        val ledger = EvidenceLedger(trackTemperature)
        var sightings = 0
        var attempted: Long? = null
        var quality: Quality? = null
        var unclearLooks = 0
        var collected = false
    }

    private class Look(val option: InspectionOption, val leaf: ActiveLeaf, val seen: LeafObservation) {
        val clear = seen.quality.usable && leaf.ledger.accepts(seen.probabilities, seen.abstained)
        val risk = if (clear) EvidenceLedger.risk(seen.probabilities) else -1f

        /** One good look settles a leaf. One the classifier cannot judge needs two, or a full-resolution photo. */
        fun settled(still: Boolean) =
            clear || (seen.quality.usable && (still || leaf.unclearLooks >= UNCLEAR_LOOKS))
    }

    private val tracker = LeafTracker()
    private val candidates = LiveCandidates()
    private val plan = ScanPlan()
    private val memory = LeafMemory<ActiveLeaf>()
    private val heights = LeafHeights(ar)
    private val advice = AdviceHold()
    private val active = mutableMapOf<Int, ActiveLeaf>()
    private val collected = LinkedHashMap<Int, CollectedLeaf>()
    private val reports = mutableMapOf<Int, LiveTrackReport>()
    private val histogram = IntArray(EvidenceLedger.MAX_VIEWS + 1)
    private var overview: ByteArray? = null
    private var overviewRank = 0f
    private var appeared = false
    private var finished = false
    private var lockedId: Int? = null
    private var advisedLock: Int? = null
    private var last: LiveFrame? = null
    private var stillAskedMs: Long? = null
    private var emptyStills = 0
    val trackerTiming = TimingSamples()

    /** A tapped leaf goes first, both for the next look and for the upload. */
    fun lock(id: Int?) {
        lockedId = id?.takeIf { it in active }
        val leaf = id?.let { active[it] } ?: return
        if (leaf.collected) candidates.markChosen(leaf.id)
    }

    fun snapshot(metrics: LiveSessionReport) = metrics.copy(
        totalTracks = reports.size,
        viewsPerTrack = histogram.toList(),
        sampleTarget = plan.goal.takeIf { it > 0 },
        trackTemperature = trackTemperature,
    )

    /** [encode] gives the whole image as a JPEG, at most once per update, for the wide photo. */
    fun observe(
        update: LeafUpdate,
        inspect: (LeafTrack) -> LeafObservation,
        encode: () -> ByteArray?,
    ): LiveFrame {
        check(!finished)
        // The worker can deliver one more image before the main thread ends the pass.
        last?.takeIf { it.complete }?.let { return it.copy(newlyCollected = null) }
        val now = update.timestampMs
        val tracks = track(update)
        val shown = tracks + held(tracks, now)
        val before = collected.size
        look(tracks, update, inspect, encode)
        heights.update(
            update.shift,
            tracks.filter { active.getValue(it.id).collected }.associateBy { active.getValue(it.id).id },
            update.upright,
            update.aspect,
        )
        val gained = collected.size > before

        val sights = shown.map { sight(it) }
        val open = sights.filter { it.whole && !it.collected }
        // Without the missed ones: a leaf that was lost and found again would count as two.
        val counted = tracks.count { whole(it.box) && !isNew(it) }
        plan.update(
            PlanUpdate(
                now = now,
                visible = shown.size,
                counted = counted,
                open = shown.count { isOpen(it) },
                collected = collected.size,
                rest = sights.any { !it.collected && !it.whole } || shown.any { isNew(it) },
                appeared = appeared,
                gained = gained,
                tapped = sights.any { it.locked && !it.collected },
                direction = update.pose?.cameraSector,
                circle = update.circle,
                ar = ar,
            ),
        )
        val wantsStill = wantsStill(open, update.still, gained, now)
        val advised = advise(sights, wantsStill, now)
        val frame = LiveFrame(
            leaves = shown.map { visible(it, now, advised) },
            timestampMs = now,
            hint = advised.hint,
            goal = plan.goal,
            collected = collected.values.toList(),
            complete = plan.complete,
            newlyCollected = if (gained) collected.keys.last() else null,
            lockedId = lockedId,
            wantsStill = wantsStill,
        )
        last = frame
        return frame
    }

    /** Leaves found in this image. A collected leaf that comes back keeps its identity. */
    private fun track(update: LeafUpdate): List<LeafTrack> {
        val now = update.timestampMs
        val begin = SystemClock.elapsedRealtimeNanos()
        val tracks = tracker.update(
            update.detections,
            now,
            shift = update.shift,
            depth = update.depth,
            locked = lockedId,
        )
        trackerTiming.addNanos(SystemClock.elapsedRealtimeNanos() - begin)
        active.keys.retainAll(tracker.activeIds)
        lockedId = lockedId?.takeIf { it in active }
        memory.carry(update.shift, now)
        appeared = false
        val inView = tracks.mapNotNullTo(mutableSetOf<ActiveLeaf>()) { active[it.id] }
        for (track in tracks) {
            val leaf = active.getOrPut(track.id) {
                val known = memory.find(track, inView)
                if (known == null) appeared = true
                (known ?: ActiveLeaf(track.id, trackTemperature)).also { inView.add(it) }
            }
            if (track.id !in reports) {
                reports[track.id] = LiveTrackReport(track.id, 0, emptyMap(), LeafState.SCANNING)
                histogram[0]++
            }
            // A still is one deliberate, steady photo. It needs no second frame to be believed.
            leaf.sightings += if (update.still) SURE_SIGHTINGS else 1
            if (leaf.collected) memory.seen(leaf, track, now)
        }
        return tracks
    }

    /** Leaves this update missed. One that is back under a new track id is not drawn twice. */
    private fun held(tracks: List<LeafTrack>, now: Long): List<LeafTrack> {
        val seen = tracks.mapTo(mutableSetOf<ActiveLeaf>()) { active.getValue(it.id) }
        return tracker.held(now).filter { track ->
            val leaf = active[track.id]
            leaf != null && leaf !in seen
        }
    }

    private fun look(
        tracks: List<LeafTrack>,
        update: LeafUpdate,
        inspect: (LeafTrack) -> LeafObservation,
        encode: () -> ByteArray?,
    ) {
        val now = update.timestampMs
        val slots = InspectionSlots.choose(options(tracks, update.still), now, update.still)
        if (slots.isEmpty()) return
        val looks = slots.map { option ->
            val leaf = active.getValue(option.track.id)
            val look = Look(option, leaf, inspect(option.track))
            leaf.attempted = now
            // A still has far more pixels than the video, so it says nothing about the next look.
            leaf.quality = look.seen.quality.takeUnless { update.still }
            if (look.seen.quality.usable && !look.clear) leaf.unclearLooks++
            look
        }
        val (old, new) = looks.partition { it.leaf.collected }
        old.forEach { improve(it, now) }
        val (tapped, others) = new.filter { it.settled(update.still) }.partition { it.option.locked }
        if (collected.size < ScanPlan.MAX_LEAVES) tapped.forEach { collect(it, tracks, now) }
        fill(others, tracks, update.still, now)

        val sharpness = looks.maxOf { it.seen.quality.weight }
        if (sharpness > 0f) considerOverview(tracks, sharpness, encode)
    }

    /** Good looks take the free places, suspicious leaves first, but not all from one part of the plant. */
    private fun fill(good: List<Look>, tracks: List<LeafTrack>, still: Boolean, now: Long) {
        // One place stays free for a tapped leaf that still needs a good look.
        val reserved = if (tracks.any { it.id == lockedId && !active.getValue(it.id).collected }) 1 else 0
        // Nothing but this photo speaks for the leaves of a still, so only its good looks can go first.
        val waiting = if (still) good.mapTo(mutableSetOf<Int>()) { it.option.track.id } else promising(tracks)
        val spread = spread(tracks, waiting)
        var rest = good.sortedByDescending { it.risk }
        // A leaf that let the others go first gets its turn in the second round.
        repeat(2) {
            rest = rest.filter { look ->
                val id = look.option.track.id
                val stays = plan.room(collected.size) <= reserved || spread?.waits(id) == true
                if (!stays) {
                    collect(look, tracks, now)
                    spread?.tried(id, look.leaf.collected)
                }
                stays
            }
        }
    }

    private fun options(tracks: List<LeafTrack>, still: Boolean): List<InspectionOption> {
        val room = plan.room(collected.size) > 0
        val spread = if (still) null else spread(tracks, promising(tracks))
        return tracks.mapNotNull { track ->
            val leaf = active.getValue(track.id)
            val locked = track.id == lockedId
            val due = leaf.collected || locked || (room && !isNew(track) && spread?.waits(track.id) != true)
            if (!due || !whole(track.box)) return@mapNotNull null
            InspectionOption(track, leaf.collected, locked, leaf.quality, leaf.attempted)
        }
    }

    /** Only a large plant is spread. In AR the directions do that. */
    private fun spread(tracks: List<LeafTrack>, waiting: Set<Int>): LeafSpread? {
        if (ar || plan.goal < ScanPlan.MAX_LEAVES) return null
        val taken = tracks.map { it.id }.filterTo(mutableSetOf<Int>()) { active.getValue(it).collected }
        return LeafSpread(tracks.associate { it.id to it.box }, taken, waiting)
    }

    /** Whole leaves to collect that the last look had nothing against. */
    private fun promising(tracks: List<LeafTrack>): Set<Int> = tracks
        .filter { track ->
            val leaf = active.getValue(track.id)
            !leaf.collected && leaf.quality?.usable != false && whole(track.box)
        }
        .mapTo(mutableSetOf<Int>()) { it.id }

    private fun collect(look: Look, tracks: List<LeafTrack>, now: Long) {
        val leaf = look.leaf
        val track = look.option.track
        val inView = tracks.mapTo(mutableSetOf<ActiveLeaf>()) { active.getValue(it.id) }
        val known = memory.lookalike(look.seen.appearance, track.world, inView)
        if (known != null) {
            active[track.id] = known
            memory.seen(known, track, now)
            return
        }
        val photo = photograph(track.box)?.takeIf { it.usable } ?: return
        val seen = look.seen
        if (look.clear) {
            leaf.ledger.observe(now, seen.probabilities, seen.quality, seen.abstained, seen.appearance, seen.pose)
        } else {
            leaf.ledger.observeUnclear(now, seen.quality)
        }
        if (!candidates.offer(leaf.id, leaf.ledger, now, photo.box, photo.jpeg, look.option.locked)) return
        leaf.collected = true
        memory.seen(leaf, track, now)
        store(look, photo)
    }

    /** A leaf that is already collected keeps the better of its photos and gains votes for the report. */
    private fun improve(look: Look, now: Long) {
        val leaf = look.leaf
        val seen = look.seen
        var photo: LeafPhoto? = null
        val take = {
            photo = photograph(look.option.track.box)?.takeIf { it.usable }
            photo != null
        }
        if (look.clear) {
            leaf.ledger.observe(now, seen.probabilities, seen.quality, seen.abstained, seen.appearance, seen.pose, take)
        } else {
            leaf.ledger.observeUnclear(now, seen.quality, take)
        }
        val better: LeafPhoto? = photo
        if (better != null && candidates.offer(leaf.id, leaf.ledger, now, better.box, better.jpeg, look.option.locked)) {
            store(look, better)
        } else {
            record(leaf)
        }
    }

    private fun store(look: Look, photo: LeafPhoto) {
        val leaf = look.leaf
        memory.looks(leaf, look.seen.appearance)
        collected[leaf.id] = CollectedLeaf(leaf.id, thumbnail(photo.jpeg), leaf.ledger.verdict.independentViews == 0)
        record(leaf)
    }

    private fun record(leaf: ActiveLeaf) {
        val verdict = leaf.ledger.verdict
        histogram[reports.getValue(leaf.id).views]--
        histogram[verdict.independentViews]++
        reports[leaf.id] = LiveTrackReport(leaf.id, verdict.independentViews, verdict.probabilities, verdict.state)
    }

    /** The wide photo names the plant. Prefer the image with the most whole leaves in it. */
    private fun considerOverview(tracks: List<LeafTrack>, sharpness: Float, encode: () -> ByteArray?) {
        val rank = tracks.count { whole(it.box, WIDE_MARGIN) } + sharpness * 0.5f
        if (overview != null && rank <= overviewRank + 0.25f) return
        overview = encode()?.takeIf { it.size in 1..LiveCandidates.MAX_PHOTO_BYTES } ?: return
        overviewRank = rank
    }

    private fun wantsStill(open: List<LeafSight>, still: Boolean, gained: Boolean, now: Long): Boolean {
        if (still) {
            emptyStills++
            stillAskedMs = null
        }
        if (gained) emptyStills = 0
        val wanted = !ar &&
            !plan.complete &&
            plan.room(collected.size) > 0 &&
            emptyStills < MAX_EMPTY_STILLS &&
            open.none { it.locked } &&
            open.count { it.problem == Hint.CLOSER } >= STILL_LEAVES
        stillAskedMs = if (wanted) stillAskedMs ?: now else null
        return wanted
    }

    private fun advise(sights: List<LeafSight>, still: Boolean, now: Long): Advice {
        // Not every phone can take the photo. Do not keep a person waiting for it.
        val awaited = still && stillAskedMs.let { it != null && now - it < STILL_WAIT_MS }
        val wanted = if (plan.complete) {
            Advice(Hint.DONE)
        } else {
            Guidance.advise(
                sights,
                still = awaited,
                move = plan.wantsMove(collected.size),
                patient = plan.idleMs < INSIST_MS,
                zoom = !ar,
                held = advice.shown?.leafId,
            )
        }
        val urgent = plan.complete || lockedId != advisedLock
        advisedLock = lockedId
        return advice.next(wanted, now, urgent)
    }

    private fun sight(track: LeafTrack): LeafSight {
        val leaf = active.getValue(track.id)
        return LeafSight(
            id = track.id,
            size = minOf(track.box.width, track.box.height),
            problem = leaf.quality?.problem,
            whole = whole(track.box),
            collected = leaf.collected,
            locked = track.id == lockedId,
        )
    }

    private fun visible(track: LeafTrack, now: Long, advised: Advice): VisibleLeaf {
        val leaf = active.getValue(track.id)
        val primary = advised.leafId == track.id && !leaf.collected
        return VisibleLeaf(
            id = track.id,
            box = track.box,
            seenMs = now,
            world = track.world,
            checking = leaf.attempted == now,
            collected = leaf.collected,
            suspicious = leaf.ledger.verdict.flagged,
            hint = if (primary) advised.hint else null,
            primary = primary,
            locked = track.id == lockedId,
            held = track.lastSeenMs != now,
        )
    }

    private fun isNew(track: LeafTrack) = active.getValue(track.id).sightings < SURE_SIGHTINGS

    private fun isOpen(track: LeafTrack): Boolean {
        val leaf = active.getValue(track.id)
        return !leaf.collected && !isNew(track) && whole(track.box)
    }

    /** A leaf cut by the edge of the screen cannot be judged. */
    private fun whole(box: Box, margin: Float = EDGE) =
        box.left > margin && box.top > margin && box.right < 1f - margin && box.bottom < 1f - margin

    /** Freeze the phone decisions before any asynchronous server result can arrive. */
    fun finish(metrics: LiveSessionReport): LiveReview {
        check(!finished)
        finished = true
        candidates.place(heights.bands(collected.keys))
        val report = snapshot(metrics).copy(tracks = reports.values.toList(), completed = true)
        return LiveReview(report, candidates, overview).also { overview = null }
    }

    private companion object {
        /** A detection seen once can be noise. It neither counts nor gets collected. */
        const val SURE_SIGHTINGS = 2
        const val UNCLEAR_LOOKS = 2
        const val EDGE = 0.004f
        const val WIDE_MARGIN = 0.02f
        const val STILL_LEAVES = 3
        const val STILL_WAIT_MS = 3_000L
        const val MAX_EMPTY_STILLS = 2

        /** After this long without a new leaf the same advice will not help. */
        const val INSIST_MS = 5_000L
        const val THUMBNAIL_PX = 96

        fun thumbnail(jpeg: ByteArray): Bitmap? = runCatching {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options)
            var sample = 1
            while (minOf(options.outWidth, options.outHeight) / (sample * 2) >= THUMBNAIL_PX) sample *= 2
            options.inJustDecodeBounds = false
            options.inSampleSize = sample
            BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options)
        }.getOrNull()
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

    /** The pass was finished, by itself or with the button, so its photos may be sent. */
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
