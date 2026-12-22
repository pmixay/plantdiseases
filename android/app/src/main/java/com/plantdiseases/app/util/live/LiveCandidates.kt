package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import kotlin.random.Random

/** One immutable upload slot. Its box marks the target leaf in its own upright photo. */
class LiveCandidate internal constructor(
    val id: Int,
    val timestampMs: Long,
    val box: Box,
    val audit: Boolean,
    private val bytes: ByteArray,
    private val merge: (AnalysisResponse) -> Boolean,
) {
    val jpeg: ByteArray get() = bytes.copyOf()

    fun apply(analysis: AnalysisResponse): Boolean = merge(analysis)
}

/**
 * One pass retains at most eight candidate JPEGs and two healthy audit JPEGs.
 * A later, less sharp observation can change a track's state without replacing
 * its best frame. Re-read the ledger before ranking or applying a response.
 */
class LiveCandidates(private val random: Random = Random.Default) {
    private class Frame(
        val id: Int,
        val ledger: EvidenceLedger,
        val timestampMs: Long,
        val box: Box,
        val bytes: ByteArray,
        val auditRank: Long,
        ownPhoto: Boolean,
    ) {
        /** Leaves in one shared frame have equal keys. A leaf's own crop is unique to its track. */
        val photoKey = if (ownPhoto) -1L - id else timestampMs
        val verdict get() = ledger.verdict
        val audit get() = verdict.state == LeafState.HEALTHY
        val priority get() = verdict.flagged
        val risk: Float
            get() = verdict.probabilities.filterKeys { it !in NON_DISEASE }.values.maxOrNull() ?: 0f
    }

    private val frames = mutableMapOf<Int, Frame>()
    private var seed = random.nextLong()
    private val samples = mutableMapOf<Int, SampleRegion>()
    private val chosen = mutableSetOf<Int>()

    // The best photo may predate the final vote. Keep sample membership independent of its timestamp.
    @Synchronized
    internal fun markSample(id: Int, region: SampleRegion) {
        samples[id] = region
    }

    @Synchronized
    internal fun markChosen(id: Int) {
        if (id in frames) chosen.add(id)
    }

    @Synchronized
    fun offer(
        trackId: Int,
        ledger: EvidenceLedger,
        timestampMs: Long,
        box: Box,
        jpeg: ByteArray,
        selected: Boolean = false,
        ownPhoto: Boolean = false,
    ) {
        val verdict = ledger.verdict
        if (verdict.serverConfirmed || verdict.bestTimestampMs != timestampMs) return
        if (!box.valid || jpeg.size !in 1..MAX_FRAME_BYTES) return
        val previous = frames[trackId]
        if (previous != null && (previous.ledger !== ledger || previous.timestampMs >= timestampMs)) return

        // A random rank per ID gives every healthy leaf one chance, even if its
        // best frame improves many times or an evicted leaf appears again.
        val rank = Random(seed xor trackId.toLong()).nextLong()
        if (selected) chosen.add(trackId)
        frames[trackId] = Frame(trackId, ledger, timestampMs, box, jpeg.copyOf(), rank, ownPhoto)
        trim()
    }

    /** A chosen frame can be SEEN with just one vote. It still needs normal confirmation. */
    @Synchronized
    fun select(): List<LiveCandidate> = trim()
        .filter { it.id in chosen || it.priority || it.audit }
        // Two leaves may use one shared frame. Its verdict has one target.
        .distinctBy { it.photoKey }
        .take(MAX_FRAMES)
        .map { frame ->
            val snapshot = frame.verdict
            LiveCandidate(frame.id, frame.timestampMs, frame.box, frame.audit, frame.bytes) { analysis ->
                synchronized(this) {
                    frames[frame.id] === frame &&
                        frame.verdict === snapshot &&
                        frame.ledger.applyConfirmation(analysis, frame.timestampMs, frame.box)
                }
            }
        }

    @Synchronized
    fun clear() {
        frames.clear()
        samples.clear()
        chosen.clear()
        seed = random.nextLong()
    }

    private fun trim(): List<Frame> {
        val valid = frames.values.filter {
            !it.verdict.serverConfirmed && it.verdict.bestTimestampMs == it.timestampMs
        }
        val (healthy, remaining) = valid.partition { it.audit }
        // Keep early SEEN frames in spare slots. A second independent view
        // can establish a healthy audit even if it is less sharp than the first.
        val ranked = remaining.sortedWith(
            compareByDescending<Frame> { it.priority }
                .thenByDescending { it.risk }
                .thenByDescending { it.verdict.independentViews }
                .thenBy { it.id },
        )
        val (flags, waiting) = ranked.partition { it.priority }
        val audits = preferSpread(healthy.sortedBy { it.auditRank })
        // Shared photos need one upload slot. Keep alternate targets only in
        // spare space, in case the first target gets a better photo later.
        // Unchosen SEEN frames cannot claim a timestamp ahead of an audit.
        val (tapped, pending) = waiting.partition { it.id in chosen }
        val rankedPhotos = preferred(preferSpread(flags) + tapped + audits) + pending
        val photos = mutableSetOf<Long>()
        val (unique, duplicates) = rankedPhotos.partition { photos.add(it.photoKey) }
        val ordered = unique + duplicates
        val keepChecks = ordered.filterNot { it.audit }.take(MAX_FRAMES)
        val keepAudits = ordered.filter { it.audit }.take(MAX_AUDITS)
        val keep = preferred(keepChecks + keepAudits)
        val retained = keep.map { it.id }.toSet()
        frames.values.removeAll {
            val evicted = it.id !in retained
            if (evicted) it.ledger.evicted(it.timestampMs)
            evicted
        }
        chosen.retainAll(frames.keys)
        return keep
    }

    private fun preferred(ranked: List<Frame>): List<Frame> =
        if (chosen.isEmpty()) ranked else ranked.sortedByDescending { it.id in chosen }

    /** First representative of each sampled region, then other samples, then the original ranking. */
    private fun preferSpread(ranked: List<Frame>): List<Frame> {
        if (samples.isEmpty()) return ranked
        val (sampled, other) = ranked.partition { it.id in samples }
        val seen = mutableSetOf<SampleRegion>()
        val (first, rest) = sampled.partition { seen.add(samples.getValue(it.id)) }
        return first + rest + other
    }

    private companion object {
        const val MAX_FRAMES = 8
        const val MAX_AUDITS = 2
        const val MAX_FRAME_BYTES = 1024 * 1024
        val NON_DISEASE = setOf("healthy", "not_a_plant", "unknown")
    }
}
