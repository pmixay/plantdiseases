package com.plantdiseases.app.util.live

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Rect
import java.nio.ByteBuffer
import java.util.concurrent.Executor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Both workers are queues that the test empties by hand, one task at a time. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScheduleTest {
    private class Worker : Executor {
        val tasks = ArrayDeque<Runnable>()

        override fun execute(task: Runnable) = tasks.addLast(task)

        fun step() = tasks.removeFirst().run()
    }

    private class Record : LivePipeline.Stages {
        val prepared = mutableListOf<Long>()
        val judged = mutableListOf<Long>()
        val steps = mutableListOf<Int>()
        val stills = mutableListOf<Int?>()
        var failures = 0
        var broken = false

        override fun prepare(frame: CameraFrame, batch: DetectorBatch) {
            prepared += frame.timestampMs
        }

        override fun detect(batch: DetectorBatch): List<LeafDetection> {
            check(!broken)
            return emptyList()
        }

        override fun judge(update: Detected) {
            judged += update.timestampMs
        }

        override fun detect(still: DetectorStill, step: Int): TileLeaves {
            steps += step
            return TileLeaves(still.tiles.frame, emptyList())
        }

        override fun judge(still: LivePipeline.StillJob, parts: List<TileLeaves>?) {
            stills += parts?.size
        }

        override fun failed(error: Throwable) {
            failures++
        }
    }

    private var now = 0L
    private val cpu = Worker()
    private val gpu = Worker()
    private val record = Record()
    private val pipeline = LivePipeline(cpu, gpu, record, clock = { now })

    private fun plane(size: Int) = YuvPlane(ByteBuffer.allocate(size * size), size, 1)

    /** A camera image at [time], if the pipeline has a use for it. */
    private fun image(time: Long): Boolean {
        now = time
        if (!pipeline.wantsFrame(now)) return false
        pipeline.offer(YuvPlanes(plane(4), plane(2), plane(2)), Rect(0, 0, 4, 4), 0, now)
        return true
    }

    @Test
    fun theNextImageIsPreparedWhileTheDetectorRunsAndAStaleOneIsReplaced() {
        assertTrue(image(1_000L))
        assertFalse(image(1_033L))
        cpu.step()
        assertEquals(1, gpu.tasks.size)
        assertTrue(image(1_066L))
        cpu.step()
        assertFalse("one image is waiting already", image(1_133L))
        assertTrue("it has waited for too long", image(1_200L))
        gpu.step()
        assertEquals(listOf(1_000L, 1_066L), record.prepared)
        while (cpu.tasks.isNotEmpty()) cpu.step()
        gpu.step()
        cpu.step()
        assertEquals(listOf(1_000L, 1_066L, 1_200L), record.prepared)
        assertEquals(listOf(1_000L, 1_200L), record.judged)
    }

    @Test
    fun aBusyCpuGetsOnlyTheNewestImage() {
        assertTrue(image(1_000L))
        assertTrue(image(1_066L))
        assertTrue(image(1_133L))
        while (cpu.tasks.isNotEmpty()) cpu.step()
        assertEquals(listOf(1_133L), record.prepared)
    }

    @Test
    fun manyImagesInARowNeverRunOutOfBuffers() {
        repeat(40) { index ->
            image(1_000L + index * 70L)
            if (cpu.tasks.isNotEmpty()) cpu.step()
            if (index % 2 == 0 && gpu.tasks.isNotEmpty()) gpu.step()
        }
        assertTrue(record.judged.size > 12)
        assertEquals(record.judged.sorted(), record.judged)
        assertEquals(0, record.failures)
    }

    @Test
    fun nothingIsShownAfterTheStop() {
        assertTrue(image(1_000L))
        cpu.step()
        gpu.step()
        pipeline.stop()
        while (cpu.tasks.isNotEmpty()) cpu.step()
        assertTrue(record.judged.isEmpty())
        assertFalse(image(2_000L))
        assertEquals(0, record.failures)
    }

    @Test
    fun aFailureEndsThePassOnce() {
        record.broken = true
        assertTrue(image(1_000L))
        cpu.step()
        gpu.step()
        assertEquals(1, record.failures)
        assertTrue(pipeline.stopped)
        assertFalse(image(2_000L))
    }

    private fun still(): LivePipeline.StillJob {
        val config = DetectorConfig(32, FloatArray(3), FloatArray(3) { 1f }, "test", 0.35f, 0.5f, 2)
        val picture = StillImage(Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888), 0)
        return LivePipeline.StillJob(picture, 1_000L, 990L, DetectorStill(config, LeafTiles(4, 4), List(5) { IntArray(0) }))
    }

    @Test
    fun aStillSharesTheDetectorWithTheVideo() {
        pipeline.offer(still())
        gpu.step()
        assertTrue(image(1_000L))
        cpu.step()
        assertEquals("the next step of the still, then the video image", 2, gpu.tasks.size)
        gpu.step()
        gpu.step()
        cpu.step()
        assertEquals(listOf(1_000L), record.judged)
        while (gpu.tasks.isNotEmpty()) gpu.step()
        while (cpu.tasks.isNotEmpty()) cpu.step()
        assertEquals((0 until 5).toList(), record.steps)
        assertEquals(listOf<Int?>(5), record.stills)
    }

    @Test
    fun aStillThatComesTooLateIsGivenBackWithoutAResult() {
        pipeline.offer(still())
        gpu.step()
        pipeline.stop()
        gpu.step()
        cpu.step()
        pipeline.offer(still())
        assertEquals(listOf(0), record.steps)
        assertEquals(listOf<Int?>(null, null), record.stills)
    }
}
