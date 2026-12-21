package com.plantdiseases.app.util.live

import kotlinx.serialization.Serializable

@Serializable
enum class ScanType { LEAF_BY_LEAF, SAMPLE }

/** A short peak survives missed tiles without ever adding detections from different frames. */
internal class ScanPlan {
    private data class Count(val time: Long, val visible: Int)

    private val peaks = ArrayDeque<Count>()
    private var confirmed = false
    var type = ScanType.LEAF_BY_LEAF
        private set
    val estimate get() = peaks.firstOrNull()?.visible ?: 0
    val target get() = if (type == ScanType.SAMPLE) SAMPLE_SIZE else estimate

    fun update(now: Long, visible: Int, sampled: Int) {
        while (peaks.isNotEmpty() && now - peaks.first().time >= WINDOW_MS) peaks.removeFirst()
        // Two dense views or a credited sample lock the goal for the pass.
        // Otherwise a single spike can age out, with a four-leaf dead band.
        if ((visible >= SAMPLE_SIZE && estimate >= SAMPLE_SIZE) || sampled > 0) confirmed = true
        while (peaks.isNotEmpty() && peaks.last().visible <= visible) peaks.removeLast()
        peaks.addLast(Count(now, visible))
        if (estimate >= SAMPLE_SIZE) type = ScanType.SAMPLE
        if (!confirmed && estimate <= EXIT_COUNT) type = ScanType.LEAF_BY_LEAF
    }

    companion object {
        const val SAMPLE_SIZE = 12
        private const val EXIT_COUNT = 8
        private const val WINDOW_MS = 3_000L
    }
}

/** A camera sector and a leaf height are different observations. Neither leaves the phone. */
internal data class SampleRegion(val band: Int?, val sector: Int?) {
    val angle = sector?.rem(ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS)
}

/** The sample is bounded even when tracks expire. Only the frame that finishes a leaf earns credit. */
internal class SampleSpread {
    private val samples = mutableMapOf<Int, SampleRegion>()
    private val times = ArrayDeque<Long>()
    private val byBand = IntArray(3)
    private val byAngle = IntArray(ArCoverageGrid.DEFAULT_AZIMUTH_SECTORS)
    private var low = Float.POSITIVE_INFINITY
    private var high = Float.NEGATIVE_INFINITY
    private var horizontal = false

    val size get() = samples.size

    fun contains(id: Int) = id in samples

    fun regions(tracks: List<LeafTrack>, sector: Int?): Map<Int, SampleRegion> {
        if (tracks.isEmpty()) return emptyMap()
        if (sector != null) {
            for (track in tracks) {
                val y = track.world?.y ?: continue
                low = minOf(low, y)
                high = maxOf(high, y)
            }
            return tracks.associate { track ->
                val y = track.world?.y
                val band = if (y != null && high - low >= MIN_HEIGHT_M) third(high - y, high - low) else null
                track.id to SampleRegion(band, sector)
            }
        }

        // Use the detected extent, even on an off-centre plant. For a flat row use left to right.
        val top = tracks.minOf { it.box.centerY }
        val bottom = tracks.maxOf { it.box.centerY }
        val left = tracks.minOf { it.box.centerX }
        val right = tracks.maxOf { it.box.centerX }
        if (size == 0) horizontal = bottom - top < MIN_SPAN && right - left >= MIN_SPAN
        val start = if (horizontal) left else top
        val span = (if (horizontal) right else bottom) - start
        return tracks.associate { track ->
            val position = if (horizontal) track.box.centerX else track.box.centerY
            val band = if (span < MIN_SPAN) third(position, 1f) else third(position - start, span)
            track.id to SampleRegion(band, null)
        }
    }

    private val Box.centerY get() = (top + bottom) / 2f
    private val Box.centerX get() = (left + right) / 2f

    private fun third(offset: Float, span: Float) = (3 * offset / span).toInt().coerceIn(0, 2)

    fun available(now: Long, sector: Int?): Int {
        while (times.isNotEmpty() && now - times.first() >= SPACING_MS) times.removeFirst()
        val free = if (sector == null) {
            PAIR_SIZE - times.size
        } else {
            PAIR_SIZE - byAngle[sector % byAngle.size]
        }
        return minOf(free, ScanPlan.SAMPLE_SIZE - size)
    }

    fun remaining(region: SampleRegion): Int = MAX_PER_BAND - (region.band?.let { byBand[it] } ?: 0)

    fun credit(id: Int, region: SampleRegion, now: Long): Boolean {
        if (contains(id) || remaining(region) <= 0 || available(now, region.sector) <= 0) return false
        samples[id] = region
        region.band?.let { byBand[it]++ }
        region.angle?.let { byAngle[it]++ }
        if (region.sector == null) times.addLast(now)
        return true
    }

    fun hint(sector: Int?): Hint {
        if (size == ScanPlan.SAMPLE_SIZE) return Hint.KEEP_GOING
        if (sector != null && byAngle[sector % byAngle.size] >= PAIR_SIZE) return Hint.MOVE_AROUND
        if (byBand.min() == byBand.max()) return Hint.KEEP_GOING
        return when (byBand.indices.minBy { byBand[it] }) {
            0 -> if (horizontal) Hint.SHOW_LEFT else Hint.SHOW_UPPER
            1 -> Hint.SHOW_MIDDLE
            else -> if (horizontal) Hint.SHOW_RIGHT else Hint.SHOW_LOWER
        }
    }

    private companion object {
        const val PAIR_SIZE = 2
        const val SPACING_MS = 3_000L
        const val MAX_PER_BAND = ScanPlan.SAMPLE_SIZE / 2
        const val MIN_SPAN = 0.05f
        const val MIN_HEIGHT_M = 0.05f
    }
}
