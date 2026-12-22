package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveCameraTest {
    private val square = Box(0f, 0f, 1f, 1f)
    private val leaf = VisibleLeaf(1, square, 0L)
    private val ask = LiveFrame(emptyList(), timestampMs = 0L, hint = Hint.KEEP_GOING, goal = 8, wantsStill = true)

    @Test
    fun theLargestOpenLeafIsFocusedNowAndThenButTapsTakePriority() {
        val meter = LeafMetering()
        val small = leaf.copy(id = 2, box = square.copy(right = 0.5f))
        val pair = listOf(small, leaf)
        assertNull(meter.target(emptyList(), 0))
        assertEquals(square, meter.target(pair, 0))
        assertNull(meter.target(listOf(small), 3999))
        assertNull(meter.target(pair, 4000))
        assertEquals(square, meter.target(pair, 8000))
        meter.tapped(9000)
        assertNull(meter.target(pair, 13999))
        assertEquals(small.box, meter.target(listOf(small), 14000))
        assertEquals(small.box, LeafMetering().target(listOf(leaf, small.copy(locked = true)), 0))
        assertEquals(small.box, LeafMetering().target(listOf(leaf.copy(collected = true), small), 0))
        assertNull(LeafMetering().target(listOf(leaf.copy(collected = true)), 0))
    }

    @Test
    fun photosAndVideoShareOneClockWhateverTheSensorCountsFrom() {
        val clock = SensorClock()
        assertNull(clock.photo(5_000_000_000L, 1_000L, 1_200L))
        assertEquals(1_000L, clock.video(5_000_000_000L, 1_000L))
        assertEquals("the image itself, not its late arrival", 1_033L, clock.video(5_033_000_000L, 1_040L))
        assertEquals(1_050L, clock.photo(5_050_000_000L, 1_030L, 1_200L))
        assertNull(clock.photo(9_000_000_000L, 1_030L, 1_200L))
        assertEquals("a timestamp that jumped starts a new count", 1_100L, clock.video(0L, 1_100L))
        assertEquals(1_133L, clock.video(33_000_000L, 1_140L))
        assertEquals("time never stands still", 1_134L, clock.video(33_000_000L, 1_130L))
    }

    @Test
    fun aPhotoNeedsAReasonAStillHandAndACoolPhone() {
        val rule = StillRule()
        assertTrue(rule.due(ask, steady = true, headroom = null, nowMs = 0L))
        assertFalse(rule.due(ask.copy(wantsStill = false), true, null, 0L))
        assertFalse(rule.due(ask, false, null, 0L))
        assertFalse(rule.due(ask, true, 0.95f, 0L))
        rule.asked(0L)
        assertFalse("one is on its way", rule.due(ask, true, 0.5f, 5_000L))
        rule.settled(used = true)
        assertFalse(rule.due(ask, true, 0.5f, 1_499L))
        assertTrue(rule.due(ask, true, 0.5f, 1_500L))
        rule.off = true
        assertFalse(rule.due(ask, true, 0.5f, 9_000L))
    }

    @Test
    fun twoPhotosInARowThatCannotBePlacedAreEnough() {
        val rule = StillRule()
        for (used in listOf(false, true, false)) rule.settled(used)
        assertTrue(rule.due(ask, true, null, 0L))
        rule.settled(used = false)
        assertFalse(rule.due(ask, true, null, 0L))
    }

    @Test
    fun theMeterCountsTheBudgetsOfOnePass() {
        val blank = LiveSessionReport("demo", 0L, 0, 0.0, 0)
        val meter = PassMeter(1_000L)
        assertNull(meter.fill(blank).cameraFps)
        repeat(31) { meter.image(1_200L + it * 33L) }
        assertEquals("without a detector the images are counted", 31, meter.fill(blank).frames)
        meter.size(1440, 1920)
        meter.ready(1_400L)
        meter.update(1_500L, ask.copy(timestampMs = 1_440L), still = false)
        meter.update(1_600L, ask.copy(leaves = listOf(leaf), timestampMs = 1_520L), still = false)
        meter.stillAsked()
        meter.stillTaken(2448, 3264)
        meter.stillDone(askedMs = 1_600L, nowMs = 2_000L)
        val found = ask.copy(leaves = listOf(leaf), collected = listOf(CollectedLeaf(1, null, false)))
        meter.update(2_000L, found, still = true)
        val report = meter.fill(blank)
        assertEquals(1_000.0 / 33, checkNotNull(report.cameraFps), 0.001)
        assertEquals(4.0, checkNotNull(report.updatesPerSecond), 0.001)
        assertEquals(500L, report.elapsedMs)
        assertEquals(3, report.frames)
        assertEquals(70.0, checkNotNull(report.latencyMs), 0.001)
        assertEquals("1440x1920", report.imageSize)
        assertEquals("2448x3264", report.stillSize)
        assertEquals(400.0, checkNotNull(report.stillMs), 0.001)
        assertEquals(listOf(1, 1), listOf(report.stills, report.stillsUsed))
        assertEquals(
            listOf(200L, 400L, 600L, 1_000L),
            listOf(report.firstImageMs, report.modelsReadyMs, report.firstBoxMs, report.firstLeafMs),
        )
    }
}
