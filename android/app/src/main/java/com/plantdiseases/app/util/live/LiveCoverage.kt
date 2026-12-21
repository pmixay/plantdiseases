package com.plantdiseases.app.util.live

/** What a pass still lacks before the plant counts as fully covered. */
internal sealed interface CoverageGap {
    /** No leaf is in view, so there is nothing to judge. */
    data object NoLeaves : CoverageGap

    /** Leaves in view that have neither a firm local verdict nor four independent views. */
    data class Leaves(val pending: Int) : CoverageGap

    /** AR only: the ring sectors around the plant seen so far, and how many are needed. */
    data class Sectors(val covered: Int, val needed: Int) : CoverageGap
}

/**
 * The one definition of "fully covered". Only a fully covered pass is sent to
 * the server and charged; a pass that ends earlier sends nothing.
 *
 * 2D: a leaf is in view and every leaf in view is finished (a firm local
 * healthy verdict from two consistent views, or four independent views).
 * AR: the same, and the camera has also visited at least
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
