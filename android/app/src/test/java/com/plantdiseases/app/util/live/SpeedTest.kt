package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Test

class SpeedTest {
    @Test fun threadRuleLeavesRoomAndUsesMoreThanOne() {
        assertEquals(1, CpuThreadRule.choose(1))
        assertEquals(2, CpuThreadRule.choose(3))
        assertEquals(4, CpuThreadRule.choose(8))
    }

    @Test fun onlyAHotPhoneSlowsDown() {
        assertEquals(66L, FramePace.intervalMs(null))
        assertEquals(66L, FramePace.intervalMs(0.1f))
        assertEquals(125L, FramePace.intervalMs(0.9f))
        assertEquals(200L, FramePace.intervalMs(1.1f))
    }

    @Test fun arLeavesTheGpuToTheCameraViewMoreOften() {
        assertEquals(listOf(100L, 160L, 250L), listOf(0.1f, 0.9f, 1.1f).map { FramePace.intervalMs(it, ar = true) })
    }

    @Test fun theRecentMeanStartsAtTheFirstValueAndFollowsTheNext() {
        val mean = RecentMean()
        assertEquals(0f, mean.value, 0f)
        mean.add(40f)
        assertEquals(40f, mean.value, 0f)
        repeat(12) { mean.add(80f) }
        assertEquals(80f, mean.value, 2f)
    }

    @Test fun thermalReadingsArePacedAndSurviveNan() {
        val readings = ArrayDeque(listOf(0.4f, Float.NaN, 0.7f))
        val sampler = ThermalSampler { readings.removeFirst() }
        assertEquals(0.4f, sampler.at(0L)!!, 0f)
        assertEquals(0.4f, sampler.at(9_999L)!!, 0f)
        assertEquals(2, readings.size)
        assertEquals(0.4f, sampler.at(10_000L)!!, 0f)
        assertEquals(0.7f, sampler.at(20_000L)!!, 0f)
        assertEquals(0.4f, sampler.first!!, 0f)
    }

    @Test fun aggregatesMeanAndP90() {
        val samples = TimingSamples()
        listOf(1L, 2L, 3L, 4L, 10L).forEach { samples.addNanos(it * 1_000_000) }
        val aggregate = samples.aggregate()
        assertEquals(4.0, aggregate.meanMs!!, 0.001)
        assertEquals(10.0, aggregate.p90Ms!!, 0.001)
        assertEquals(5, aggregate.count)
    }

    @Test
    fun aLongPassKeepsTheWholeMeanAndRefreshesTheCachedSummary() {
        val samples = TimingSamples()
        repeat(5_000) { samples.addNanos(1_000_000L) }
        assertEquals(StageAggregate(1.0, 1.0, 5_000), samples.aggregate())
        samples.addNanos(5_002_000_000L)
        samples.addNanos(-1L)
        assertEquals(StageAggregate(2.0, 1.0, 5_001), samples.aggregate())
    }
}
