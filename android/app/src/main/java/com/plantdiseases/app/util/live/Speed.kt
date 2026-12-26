package com.plantdiseases.app.util.live

import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.random.Random

/** Leaves one core for CameraX, UI and ARCore while using the big/mid CPU pool. */
internal object CpuThreadRule {
    fun choose(availableProcessors: Int): Int = when {
        availableProcessors <= 1 -> 1
        else -> min(4, max(2, availableProcessors - 1))
    }
}

/**
 * The shortest time between two detector updates. A cool phone runs as fast as it can up to 15 a
 * second. ARCore needs the same processors for the camera view, so AR asks for less. Headroom of 1.0
 * is where Android starts severe throttling.
 */
internal object FramePace {
    const val WARM = 0.85f
    const val HOT = 0.95f

    fun intervalMs(headroom: Float?, ar: Boolean = false): Long = when {
        headroom == null || headroom < WARM -> if (ar) 100L else 66L
        headroom < HOT -> if (ar) 160L else 125L
        else -> if (ar) 250L else 200L
    }
}

/** Android returns NaN when the headroom is polled too often. Keep the last good reading. */
internal class ThermalSampler(private val read: () -> Float?) {
    private var polledMs: Long? = null
    var first: Float? = null
        private set
    var latest: Float? = null
        private set

    fun at(nowMs: Long): Float? {
        val last = polledMs
        if (last == null || nowMs - last >= POLL_MS) {
            polledMs = nowMs
            read()?.takeIf { it.isFinite() }?.let {
                latest = it
                if (first == null) first = it
            }
        }
        return latest
    }

    private companion object {
        const val POLL_MS = 10_000L
    }
}

internal data class StageAggregate(val meanMs: Double? = null, val p90Ms: Double? = null, val count: Int = 0)

/** One thread adds, another may read. */
internal class TimingSamples {
    // Keep an exact mean and a uniform reservoir for p90 on long, untimed passes.
    private val values = DoubleArray(4096)
    private var count = 0
    private var total = 0.0
    private var cached: StageAggregate? = null

    @Synchronized
    fun addNanos(nanos: Long) {
        if (nanos < 0) return
        val ms = nanos / 1e6
        total += ms
        count++
        val index = if (count <= values.size) count - 1 else Random.nextInt(count)
        if (index < values.size) values[index] = ms
        cached = null
    }

    @Synchronized
    fun aggregate(): StageAggregate {
        cached?.let { return it }
        if (count == 0) return StageAggregate()
        val sorted = values.copyOf(minOf(count, values.size))
        sorted.sort()
        val p90 = sorted[ceil(sorted.size * 0.90).toInt() - 1]
        return StageAggregate(total / count, p90, count).also { cached = it }
    }
}

/** A running mean that follows the last few values. Zero until the first one. */
internal class RecentMean {
    @Volatile
    var value = 0f
        private set

    fun add(next: Float) {
        value = if (value == 0f) next else value + (next - value) * 0.25f
    }
}
