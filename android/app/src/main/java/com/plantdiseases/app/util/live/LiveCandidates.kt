package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse

/**
 * One immutable upload slot. Its box marks the target leaf in its own upright photo. [band] is the
 * leaf's place in the plant, 0 upper to 2 lower. A second view shares its leaf's [id].
 */
class LiveCandidate internal constructor(
    val id: Int,
    val timestampMs: Long,
    val box: Box,
    val audit: Boolean,
    val band: Int?,
    val view: Int,
    private val bytes: ByteArray,
    private val merge: (AnalysisResponse) -> Boolean,
) {
    val primary get() = view == 0
    val jpeg: ByteArray get() = bytes.copyOf()

    /** Confirms the leaf's own photo. The answer for a second view never touches the ledger. */
    fun apply(analysis: AnalysisResponse): Boolean = merge(analysis)
}

/**
 * One pass retains the best photo of at most [KEPT] leaves, each with at most one second view.
 * A later, less sharp observation can change a track's state without replacing
 * its best frame. Re-read the ledger before ranking or applying a response.
 */
class LiveCandidates {
    private class Photo(val timestampMs: Long, val box: Box, val bytes: ByteArray)

    private class Leaf(val id: Int, val ledger: EvidenceLedger) {
        var photo: Photo? = null
        var second: Photo? = null
        val verdict get() = ledger.verdict
        val audit get() = verdict.state == LeafState.HEALTHY
        val priority get() = verdict.flagged
        val risk: Float
            get() = verdict.probabilities.filterKeys { it !in NON_DISEASE }.values.maxOrNull() ?: 0f

        /** The ledger names the photos to keep. The best one may step back to the second view. */
        fun add(added: Photo) {
            val photos = listOfNotNull(photo, second, added)
            photo = photos.lastOrNull { it.timestampMs == verdict.bestTimestampMs }
            second = photos.lastOrNull { it.timestampMs == ledger.alternateMs }
        }
    }

    private val leaves = mutableMapOf<Int, Leaf>()
    private val samples = mutableMapOf<Int, SampleRegion>()
    private val bands = mutableMapOf<Int, Int>()
    private val chosen = mutableSetOf<Int>()

    /** Leaves with a photo. */
    internal val size: Int @Synchronized get() = leaves.size

    // The best photo may predate the final vote. Keep sample membership independent of its timestamp.
    @Synchronized
    internal fun markSample(id: Int, region: SampleRegion) {
        samples[id] = region
    }

    @Synchronized
    internal fun markChosen(id: Int) {
        if (id in leaves) chosen.add(id)
    }

    @Synchronized
    internal fun markBand(id: Int, band: Int) {
        bands[id] = band
    }

    @Synchronized
    fun offer(
        trackId: Int,
        ledger: EvidenceLedger,
        timestampMs: Long,
        box: Box,
        jpeg: ByteArray,
        selected: Boolean = false,
    ) {
        val best = ledger.verdict.bestTimestampMs
        if (ledger.verdict.serverConfirmed || (timestampMs != best && timestampMs != ledger.alternateMs)) return
        if (!UploadGuard.sendable(jpeg, box)) return
        val previous = leaves[trackId]
        if (previous != null && previous.ledger !== ledger) return
        // A second view needs its leaf's own photo, or there is no answer to compare it with.
        if (previous == null && timestampMs != best) return

        val leaf = previous ?: Leaf(trackId, ledger)
        if (selected) chosen.add(trackId)
        leaf.add(Photo(timestampMs, box, jpeg.copyOf()))
        leaves[trackId] = leaf
        trim()
    }

    /**
     * At most eight photos: the best one of each leaf first, then second views in the slots left.
     * Leaves the phone already found healthy fill the slots too, because only the server's answer counts.
     */
    @Synchronized
    fun select(): List<LiveCandidate> {
        val sent = trim().take(LiveTuning.SAMPLE_SIZE)
        val seconds = sent.filter { it.second != null }
            .sortedWith(compareByDescending<Leaf> { it.priority }.thenByDescending { it.id in chosen })
            .take(LiveTuning.SAMPLE_SIZE - sent.size)
        return sent.map { candidate(it, checkNotNull(it.photo), 0) } + seconds.map { candidate(it, checkNotNull(it.second), 1) }
    }

    private fun candidate(leaf: Leaf, photo: Photo, view: Int): LiveCandidate {
        val snapshot = leaf.verdict
        return LiveCandidate(leaf.id, photo.timestampMs, photo.box, leaf.audit, bands[leaf.id], view, photo.bytes) { analysis ->
            synchronized(this) {
                view == 0 &&
                    leaves[leaf.id] === leaf &&
                    leaf.photo === photo &&
                    leaf.verdict === snapshot &&
                    leaf.ledger.applyConfirmation(analysis, photo.timestampMs, photo.box)
            }
        }
    }

    @Synchronized
    fun clear() {
        leaves.clear()
        samples.clear()
        bands.clear()
        chosen.clear()
    }

    /** Suspicious leaves first, then unclear and healthy ones. In each group tapped leaves lead, then the highest risk. */
    private fun trim(): List<Leaf> {
        val ranked = leaves.values
            .filter { leaf ->
                !leaf.verdict.serverConfirmed && leaf.photo?.let { it.timestampMs == leaf.verdict.bestTimestampMs } == true
            }
            .sortedWith(
                compareByDescending<Leaf> { it.risk }
                    .thenByDescending { it.verdict.independentViews }
                    .thenBy { it.id },
            )
        val (flags, others) = ranked.partition { it.priority }
        val (healthy, unclear) = others.partition { it.audit }
        val keep = listOf(flags, unclear, healthy).flatMap(::tappedFirst).take(KEPT)
        val retained = keep.mapTo(HashSet()) { it.id }
        leaves.values.removeAll { leaf ->
            val evicted = leaf.id !in retained
            if (evicted) leaf.photo?.let { leaf.ledger.evicted(it.timestampMs) }
            evicted
        }
        chosen.retainAll(leaves.keys)
        return keep
    }

    private fun tappedFirst(group: List<Leaf>): List<Leaf> {
        val (tapped, other) = group.partition { it.id in chosen }
        return tapped + preferSpread(other)
    }

    /** First representative of each sampled region, then other samples, then the original ranking. */
    private fun preferSpread(ranked: List<Leaf>): List<Leaf> {
        if (samples.isEmpty()) return ranked
        val (sampled, other) = ranked.partition { it.id in samples }
        val seen = mutableSetOf<SampleRegion>()
        val (first, rest) = sampled.partition { seen.add(samples.getValue(it.id)) }
        return first + rest + other
    }

    private companion object {
        /** Two more than one request carries, because a later vote can change the order. */
        const val KEPT = LiveTuning.SAMPLE_SIZE + 2
        val NON_DISEASE = setOf("healthy", "not_a_plant", "unknown")
    }
}
