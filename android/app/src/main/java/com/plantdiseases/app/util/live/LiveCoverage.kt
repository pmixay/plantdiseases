package com.plantdiseases.app.util.live

/** The worker may finish another frame before the main thread handles coverage. */
internal class LiveFrameGate(private val ar: Boolean) {
    @Volatile
    private var nextAt = 0L

    fun ready(now: Long) = now >= nextAt

    fun stop() {
        nextAt = Long.MAX_VALUE
    }

    fun recorded(now: Long, headroom: Float?, frame: LiveFrame?, progress: ArProgress?) {
        if (LiveCoverage.complete(frame, progress, ar)) {
            stop()
        } else {
            nextAt = now + FramePace.intervalMs(headroom)
        }
    }
}

/** What a pass still lacks before the plant counts as fully covered. */
internal sealed interface CoverageGap {
    /** No leaf is in view, so there is nothing to judge. */
    data object NoLeaves : CoverageGap

    /** Remaining checks, including any unfinished flags. */
    data class Leaves(val pending: Int) : CoverageGap

    /** AR only: the ring sectors around the plant seen so far, and how many are needed. */
    data class Sectors(val covered: Int, val needed: Int) : CoverageGap
}

/**
 * The one definition of "fully covered". Only a fully covered pass is sent to
 * the server and charged; a pass that ends earlier sends nothing.
 *
 * LiveFrame requires a visible leaf, the current goal and no outstanding
 * flags. AR also requires the camera to have visited at least
 * [Guidance.MIN_COVERAGE] of the ring sectors around the plant anchor.
 */
internal object LiveCoverage {
    fun gap(frame: LiveFrame?, progress: ArProgress?, ar: Boolean): CoverageGap? {
        if (ar) {
            // Without AR progress the pass has no anchor yet, so no sector counts.
            val total = progress?.total ?: ArCoverageGrid().totalSectors
            val covered = progress?.covered?.size ?: 0
            if (progress?.sufficient != true) return CoverageGap.Sectors(covered, sectorsNeeded(total))
        }
        return when {
            frame == null || frame.leaves.isEmpty() -> CoverageGap.NoLeaves
            !frame.ready -> CoverageGap.Leaves(frame.pending.coerceAtLeast(1))
            else -> null
        }
    }

    fun complete(frame: LiveFrame?, progress: ArProgress?, ar: Boolean): Boolean = gap(frame, progress, ar) == null

    /** The smallest sector count whose fraction reaches [Guidance.MIN_COVERAGE]. */
    fun sectorsNeeded(total: Int): Int = (1..total).first { it.toFloat() / total >= Guidance.MIN_COVERAGE }
}
