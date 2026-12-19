package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.AnalysisResponse
import kotlin.random.Random

/** One immutable upload slot. Its bytes and target box always refer to the same upright frame. */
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
    ) {
        val verdict get() = ledger.verdict
        val audit get() = verdict.state == LeafState.HEALTHY
        val priority get() = verdict.state == LeafState.UNSURE
        val risk: Float
            get() = verdict.probabilities.filterKeys { it !in NON_DISEASE }.values.maxOrNull() ?: 0f
    }

    private val frames = mutableMapOf<Int, Frame>()
    private var seed = random.nextLong()

    @Synchronized
    fun offer(trackId: Int, ledger: EvidenceLedger, timestampMs: Long, box: Box, jpeg: ByteArray) {
        val verdict = ledger.verdict
        if (verdict.serverConfirmed || verdict.bestTimestampMs != timestampMs) return
        if (!box.valid || jpeg.size !in 1..MAX_FRAME_BYTES) return
        val previous = frames[trackId]
        if (previous != null && (previous.ledger !== ledger || previous.timestampMs >= timestampMs)) return

        // A random rank per ID gives every healthy leaf one chance, even if its
        // best frame improves many times or an evicted leaf appears again.
        val rank = Random(seed xor trackId.toLong()).nextLong()
        frames[trackId] = Frame(trackId, ledger, timestampMs, box, jpeg.copyOf(), rank)
        trim()
    }

    /** Concerning leaves take precedence. Audits use only spare upload slots. */
    @Synchronized
    fun select(): List<LiveCandidate> = trim()
        .filter { it.priority || it.audit }
        // Two leaves may use one upright image. A whole-frame verdict has one target.
        .distinctBy { it.timestampMs }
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
        val keep = ranked.take(MAX_FRAMES) + healthy.sortedBy { it.auditRank }.take(MAX_AUDITS)
        frames.keys.retainAll(keep.map { it.id }.toSet())
        return keep
    }

    private companion object {
        const val MAX_FRAMES = 8
        const val MAX_AUDITS = 2
        const val MAX_FRAME_BYTES = 1024 * 1024
        val NON_DISEASE = setOf("healthy", "not_a_plant", "unknown")
    }
}
