package com.plantdiseases.app.util.live

internal data class InspectionOption(
    val track: LeafTrack,
    val verdict: LeafVerdict,
    val region: SampleRegion? = null,
    val quality: Quality? = null,
    val attempted: Long? = null,
    val locked: Boolean = false,
    val needsCapture: Boolean = false,
) {
    // Until the first crop, the short side is the best available proxy for usable pixels.
    val merit = minOf(track.box.width, track.box.height) * (quality?.weight ?: 0.5f)
}

/** Choose from current detections only. Reserve places within the pair before doing any inference. */
internal object InspectionSlots {
    private const val LIMIT = 2
    private const val RETRY_MS = 600L

    fun choose(
        options: List<InspectionOption>,
        now: Long,
        spread: SampleSpread?,
        sector: Int?,
    ): List<InspectionOption> {
        val chosen = ArrayList<InspectionOption>(LIMIT)
        val pending = options.filter { !it.verdict.finished || it.needsCapture }
        val room = spread?.available(now, sector) ?: LIMIT
        repeat(LIMIT) {
            val first = chosen.firstOrNull()
            val next = pending.asSequence()
                .filter { it !== first }
                .filter { it.locked || it.verdict.flagged || (chosen.size < room && eligible(it, first, spread)) }
                .maxWithOrNull(
                    compareBy<InspectionOption> { it.locked }
                        .thenBy { it.verdict.flagged }
                        .thenBy { it.quality?.usable != false || now - (it.attempted ?: 0L) >= RETRY_MS }
                        .thenBy { priority(it, first, spread) }
                        .thenBy { it.verdict.independentViews }
                        .thenBy { it.merit }
                        .thenBy { it.track.score }
                        .thenByDescending { it.attempted ?: -1L },
                ) ?: return chosen
            chosen.add(next)
        }
        return chosen
    }

    private fun eligible(option: InspectionOption, first: InspectionOption?, spread: SampleSpread?): Boolean {
        val region = option.region ?: return true
        val reserved = if (region.band != null && first?.region?.band == region.band) 1 else 0
        return checkNotNull(spread).remaining(region) > reserved
    }

    private fun priority(option: InspectionOption, first: InspectionOption?, spread: SampleSpread?): Int {
        val region = option.region ?: return 0
        if (region.band == null) return 0
        val reserved = if (first?.region?.band == region.band) 1 else 0
        return checkNotNull(spread).remaining(region) - reserved
    }
}
