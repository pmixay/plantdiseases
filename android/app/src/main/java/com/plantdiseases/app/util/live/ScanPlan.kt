package com.plantdiseases.app.util.live

import kotlinx.serialization.Serializable

@Serializable
enum class ScanType { LEAF_BY_LEAF, SAMPLE }

/** A short peak survives missed tiles without ever adding detections from different frames. */
internal class ScanPlan {
    private data class Count(val time: Long, val visible: Int)

    private val peaks = ArrayDeque<Count>()
    private var denseAt: Long? = null
    private var credited = 0
    var type = ScanType.LEAF_BY_LEAF
        private set
    val estimate get() = peaks.firstOrNull()?.visible ?: 0

    /**
     * A sample wants a fixed number of leaves. A plant that keeps showing a few less than that has
     * no more, so the goal follows it. Even fewer mean a close look at a part of a larger plant.
     */
    val target: Int
        get() = when {
            type == ScanType.LEAF_BY_LEAF -> estimate
            estimate > LiveTuning.DENSE_EXIT -> estimate.coerceIn(minOf(credited, LiveTuning.SAMPLE_SIZE), LiveTuning.SAMPLE_SIZE)
            else -> LiveTuning.SAMPLE_SIZE
        }

    /** [visible] counts the leaves in view that can be judged, [sampled] the credited ones. */
    fun update(now: Long, visible: Int, sampled: Int) {
        while (peaks.isNotEmpty() && now - peaks.first().time >= LiveTuning.DENSE_WINDOW_MS) peaks.removeFirst()
        while (peaks.isNotEmpty() && peaks.last().visible <= visible) peaks.removeLast()
        peaks.addLast(Count(now, visible))
        credited = sampled
        if (visible >= LiveTuning.DENSE_LEAVES) {
            // One spike of duplicates is not a dense plant. A second dense view confirms it.
            if (denseAt?.let { now - it < LiveTuning.DENSE_WINDOW_MS } == true) type = ScanType.SAMPLE
            denseAt = now
        }
        if (sampled == 0 && estimate <= LiveTuning.DENSE_EXIT) type = ScanType.LEAF_BY_LEAF
    }

    /** The pass gave up on one of the counted leaves. The goal must not wait for the peak to age. */
    fun skipped() {
        for (i in peaks.indices) peaks[i] = peaks[i].copy(visible = maxOf(0, peaks[i].visible - 1))
    }
}

/**
 * Thirds of the plant from top to bottom. In 2D they come from the leaves seen together, in AR from
 * the heights of leaves with a repeated depth reading.
 */
internal class LeafBands {
    private class Height(val y: Float, val seenMs: Long)

    private val heights = mutableMapOf<Int, Height>()
    private var ar = false
    private var top = 0f
    private var span = 0f

    /** [tracks] are the leaves in view that can be judged. A pot below them must not move the thirds. */
    fun update(tracks: List<LeafTrack>, now: Long, ar: Boolean) {
        this.ar = ar
        span = 0f
        if (ar) return measure(tracks, now)
        if (tracks.isEmpty()) return
        top = tracks.minOf { it.box.centerY }
        span = tracks.maxOf { it.box.centerY } - top
    }

    /** One wrong reading or a leaf of a plant on the floor cannot stretch the range: drop both ends, and forget. */
    private fun measure(tracks: List<LeafTrack>, now: Long) {
        for (track in tracks) {
            if (track.stableDepth) track.world?.let { heights[track.id] = Height(it.y, now) }
        }
        heights.values.removeAll { now - it.seenMs >= MEMORY_MS }
        if (heights.isEmpty()) return
        val sorted = heights.values.map { it.y }.sorted()
        val drop = if (sorted.size >= TRIM_FROM) 1 else 0
        top = sorted[sorted.size - 1 - drop]
        span = top - sorted[drop]
    }

    /** 0 upper, 1 middle, 2 lower. Null when the leaves lie too close together to tell. */
    fun of(track: LeafTrack): Int? {
        if (span < MIN_SPAN) return null
        val offset = if (ar) top - (track.world?.y ?: return null) else track.box.centerY - top
        return third(offset, span)
    }

    companion object {
        /** A share of the frame height in 2D, metres in AR. */
        const val MIN_SPAN = 0.05f
        private const val MEMORY_MS = 5_000L
        private const val TRIM_FROM = 5

        fun third(offset: Float, span: Float) = (3 * offset / span).toInt().coerceIn(0, 2)
    }
}

/** A camera sector and a leaf height are different observations. Neither leaves the phone. */
internal data class SampleRegion(val band: Int?, val sector: Int?) {
    val angle = sector?.rem(ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS)
}

/** The sample is bounded even when tracks expire. Credit the settling frame or an approved tap capture. */
internal class SampleSpread {
    private val samples = mutableMapOf<Int, SampleRegion>()
    private val times = ArrayDeque<Long>()
    private val byBand = IntArray(3)
    private val byAngle = IntArray(ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS)
    private val waiting = BooleanArray(3)
    private var horizontal = false
    private var left = 0f
    private var width = 0f

    val size get() = samples.size

    fun contains(id: Int) = id in samples

    /** Regions of the leaves in view that can be judged, for this update only. */
    fun regions(tracks: List<LeafTrack>, sector: Int?, bands: LeafBands): Map<Int, SampleRegion> {
        waiting.fill(false)
        if (tracks.isEmpty()) return emptyMap()
        if (sector == null) {
            // Use the detected extent, even on an off-centre plant. For a flat row use left to right.
            left = tracks.minOf { it.box.centerX }
            width = tracks.maxOf { it.box.centerX } - left
            if (size == 0) horizontal = bands.of(tracks.first()) == null && width >= LeafBands.MIN_SPAN
        }
        return tracks.associate { track ->
            val region = SampleRegion(band(track, sector, bands), sector)
            if (!contains(track.id)) region.band?.let { waiting[it] = true }
            track.id to region
        }
    }

    private fun band(track: LeafTrack, sector: Int?, bands: LeafBands): Int? = when {
        sector != null -> bands.of(track)
        !horizontal -> bands.of(track) ?: LeafBands.third(track.box.centerY, 1f)
        width < LeafBands.MIN_SPAN -> LeafBands.third(track.box.centerX, 1f)
        else -> LeafBands.third(track.box.centerX - left, width)
    }

    fun available(now: Long, sector: Int?): Int {
        while (times.isNotEmpty() && now - times.first() >= LiveTuning.SAMPLE_SPACING_MS) times.removeFirst()
        val free = if (sector == null) {
            PAIR_SIZE - times.size
        } else {
            MAX_PER_ANGLE - byAngle[sector % byAngle.size]
        }
        return minOf(free, LiveTuning.SAMPLE_SIZE - size)
    }

    /** A full band gives way when no uncredited leaf of another band is in view. */
    fun remaining(region: SampleRegion): Int {
        val band = region.band ?: return MAX_PER_BAND
        val free = MAX_PER_BAND - byBand[band]
        if (free > 0) return free
        return if (waiting.indices.any { it != band && waiting[it] }) 0 else LiveTuning.SAMPLE_SIZE - size
    }

    fun credit(id: Int, region: SampleRegion, now: Long): Boolean {
        if (contains(id) || remaining(region) <= 0 || available(now, region.sector) <= 0) return false
        samples[id] = region
        region.band?.let { byBand[it]++ }
        region.angle?.let { byAngle[it]++ }
        if (region.sector == null) times.addLast(now)
        return true
    }

    fun hint(sector: Int?): Hint {
        if (size == LiveTuning.SAMPLE_SIZE) return Hint.KEEP_GOING
        if (sector != null && byAngle[sector % byAngle.size] >= MAX_PER_ANGLE) return Hint.MOVE_AROUND
        if (byBand.min() == byBand.max()) return Hint.KEEP_GOING
        return when (byBand.indices.minBy { byBand[it] }) {
            0 -> if (horizontal) Hint.SHOW_LEFT else Hint.SHOW_UPPER
            1 -> Hint.SHOW_MIDDLE
            else -> if (horizontal) Hint.SHOW_RIGHT else Hint.SHOW_LOWER
        }
    }

    private companion object {
        const val PAIR_SIZE = 2
        const val MAX_PER_BAND = LiveTuning.SAMPLE_SIZE / 2

        /** As many as let the least number of angles fill the sample. */
        const val MAX_PER_ANGLE = (LiveTuning.SAMPLE_SIZE + LiveTuning.AR_MIN_ANGLES - 1) / LiveTuning.AR_MIN_ANGLES
    }
}
