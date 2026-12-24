package com.plantdiseases.app.util.live

internal data class InspectionOption(
    val track: LeafTrack,
    val verdict: LeafVerdict,
    val region: SampleRegion? = null,
    val quality: Quality? = null,
    val attempted: Long? = null,
    val locked: Boolean = false,
    val needsCapture: Boolean = false,
    val needsCredit: Boolean = false,
    val settled: Boolean = verdict.finished,
    /** The last look gave no vote: too small, blurred, badly lit or refused by Aqua. */
    val rejected: Boolean = quality?.usable == false,
    /**
     * More looks would only help: the leaf has enough of them and waits for time, or it is settled
     * without a photo from a second view. Only spare places go to it, at the pace of a retry.
     */
    val optional: Boolean = false,
) {
    val flagged = verdict.flagged && !settled && !optional

    // Until the first crop, the short side is the best available proxy for usable pixels.
    val merit = minOf(track.box.width, track.box.height) * (quality?.weight ?: 0.5f)

    fun rested(now: Long) = attempted == null || now - attempted >= LiveTuning.LOOK_RETRY_MS
}

/** Choose from current detections only. Reserve places within the group before doing any inference. */
internal object InspectionSlots {
    fun choose(
        options: List<InspectionOption>,
        now: Long,
        spread: SampleSpread?,
        sector: Int?,
        limit: Int = LiveTuning.INSPECTIONS,
    ): List<InspectionOption> {
        val chosen = ArrayList<InspectionOption>(limit)
        // A leaf may have settled before sample mode began, or while a
        // spacing limit was full. Recheck it without reopening the verdict.
        val pending = options.filterTo(ArrayList(options.size)) {
            val sampled = spread?.contains(it.track.id) == true
            it.needsCapture || it.needsCredit || (!it.settled && !it.optional && (it.locked || it.flagged || !sampled))
        }
        val order = compareBy<InspectionOption> { it.locked }
            // A refused leaf waits, a suspicious one too. Otherwise two that are always refused would hold every place.
            .thenBy { !it.rejected || it.rested(now) }
            .thenBy { it.flagged }
            .thenBy { !it.rejected }
            .thenBy { priority(it, chosen, spread) }
            // Take turns, so all leaves in view settle together. Among equals the larger and sharper one leads.
            .thenByDescending { it.attempted ?: -1L }
            .thenBy { it.merit }
            .thenBy { it.track.score }
        val room = spread?.available(now, sector) ?: limit
        while (chosen.size < limit) {
            val free = room - chosen.count { reserves(it, spread) }
            val next = pending.asSequence()
                .filter { it.locked || it.flagged || (free > 0 && eligible(it, chosen, spread)) }
                .maxWithOrNull(order) ?: break
            chosen.add(next)
            pending.removeAll { it === next }
        }
        if (chosen.size < limit) {
            options.asSequence()
                .filter { option -> option.optional && option.rested(now) && chosen.none { it === option } }
                .sortedBy { it.attempted ?: -1L }
                .take(limit - chosen.size)
                .toCollection(chosen)
        }
        return chosen
    }

    /** An uncredited leaf may earn a place in the sample with this look. */
    private fun reserves(option: InspectionOption, spread: SampleSpread?): Boolean =
        spread != null && !spread.contains(option.track.id) && eligible(option, emptyList(), spread)

    private fun reserved(band: Int?, chosen: List<InspectionOption>, spread: SampleSpread?): Int =
        if (band == null) 0 else chosen.count { it.region?.band == band && reserves(it, spread) }

    private fun eligible(option: InspectionOption, chosen: List<InspectionOption>, spread: SampleSpread?): Boolean {
        val region = option.region ?: return true
        return checkNotNull(spread).remaining(region) > reserved(region.band, chosen, spread)
    }

    private fun priority(option: InspectionOption, chosen: List<InspectionOption>, spread: SampleSpread?): Int {
        val region = option.region ?: return 0
        if (region.band == null) return 0
        return checkNotNull(spread).remaining(region) - reserved(region.band, chosen, spread)
    }
}
