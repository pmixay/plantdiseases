package com.plantdiseases.app.util.live

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Rect
import androidx.test.core.app.ApplicationProvider
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executor
import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The whole path of an image without a camera and a model: copy, input, boxes, tracks, still. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveFrameAnalyzerTest {
    private class Shown(val frame: LiveFrame, val still: Boolean)

    private class Screen : LiveFrameAnalyzer.Listener {
        val shown = mutableListOf<Shown>()
        val stills = mutableListOf<Boolean>()
        val failures = mutableListOf<Throwable>()

        override fun onUpdate(frame: LiveFrame, still: Boolean, workNs: Long) {
            shown += Shown(frame, still)
        }

        override fun onStill(used: Boolean, askedMs: Long) {
            stills += used
        }

        override fun onFailed(error: Throwable) {
            failures += error
        }
    }

    /** One leaf in the middle half of whatever picture it is given. */
    private object MiddleLeaf : DetectorRunner {
        override fun run(input: ByteBuffer) = floatArrayOf(16f, 16f, 16f, 16f, 0.9f)

        override fun close() = Unit
    }

    private val screen = Screen()
    private val motion = CameraMotion()
    private val tasks = ArrayDeque<Runnable>()
    private val worker = Executor(tasks::addLast)
    private val start = 10_000L

    private fun analyzer(tilt: PhoneTilt = PhoneTilt()): LiveFrameAnalyzer {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("analyzer", Context.MODE_PRIVATE)
        val config = DetectorConfig(32, FloatArray(3), FloatArray(3) { 1f }, "test", 0.35f, 0.5f, 8)
        val bundle = LiveModelManager.InstalledBundle(32, File("test"), File("json"), "sha", "classes", "pair", "v7")
        val selection = DetectorSelection(prefs, DetectorGraph(bundle, config, 5, "other"), null, gpu = false) { _, _ -> MiddleLeaf }
        assertTrue(selection.advance())
        return LiveFrameAnalyzer(LeafDetector(selection), null, motion, screen, tilt = tilt)
    }

    private fun shade(x: Int, y: Int) = (120 + 40 * sin(x * 0.31) * cos(y * 0.23) + 30 * cos(x * 0.13 + y * 0.19)).toInt()

    private fun plane(size: Int, value: (Int, Int) -> Int): YuvPlane {
        val bytes = ByteArray(size * size) { value(it % size, it / size).toByte() }
        return YuvPlane(ByteBuffer.wrap(bytes), size, 1)
    }

    private fun video(pipeline: LivePipeline, time: Long) {
        val planes = YuvPlanes(plane(96, ::shade), plane(48) { _, _ -> 110 }, plane(48) { _, _ -> 120 })
        motion.track(planes.y, 0, 0, 96, 96, 0, time)
        pipeline.offer(planes, Rect(0, 0, 96, 96), 0, time)
        while (tasks.isNotEmpty()) tasks.removeFirst().run()
    }

    @Test
    fun videoImagesAndAStillEndUpInOnePass() {
        val analyzer = analyzer()
        val pipeline = LivePipeline(worker, worker, analyzer)
        repeat(3) { video(pipeline, start + it * 100L) }
        assertEquals(emptyList<Throwable>(), screen.failures)
        assertEquals(listOf(start, start + 100L, start + 200L), screen.shown.map { it.frame.timestampMs })
        val leaves = screen.shown.map { it.frame.leaves.single() }
        assertEquals(1, leaves.map { it.id }.distinct().size)
        assertEquals(0.25f, leaves.last().box.left, 0.001f)
        assertEquals(0.75f, leaves.last().box.bottom, 0.001f)

        val colors = IntArray(192 * 192) { (0xff shl 24) or shade(it % 192 / 2, it / 192 / 2) * 0x10101 }
        val picture = StillImage(Bitmap.createBitmap(colors, 192, 192, Bitmap.Config.ARGB_8888), 0)
        val scaled = DetectorStill.of(picture, analyzer.config)
        assertEquals("the whole picture and four parts of it", 5, scaled.steps)
        pipeline.offer(LivePipeline.StillJob(picture, start + 150L, start + 140L, scaled))
        while (tasks.isNotEmpty()) tasks.removeFirst().run()
        assertEquals(emptyList<Throwable>(), screen.failures)
        assertEquals(listOf(true), screen.stills)
        val still = screen.shown.last()
        assertTrue(still.still)
        assertEquals(start + 201L, still.frame.timestampMs)
        assertTrue(leaves.last().id in still.frame.leaves.map { it.id })

        val report = analyzer.finish(LiveSessionReport("demo", 0L, 4, 0.0, 0)).report
        assertEquals(32, report.inputSize)
        assertEquals("v7", report.modelVersion)
        assertEquals("cpu", report.delegate)
        assertEquals(3, report.detectorFrames)
        assertEquals(null, report.aquaAccelerator)
        assertTrue(report.totalTracks >= 1)
    }

    @Test
    fun aStillFromBeforeAnUnknownMoveIsLeftOut() {
        val analyzer = analyzer()
        val pipeline = LivePipeline(worker, worker, analyzer)
        video(pipeline, start)
        val picture = StillImage(Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888), 0)
        val scaled = DetectorStill.of(picture, analyzer.config)
        pipeline.offer(LivePipeline.StillJob(picture, start - 5_000L, start - 5_000L, scaled))
        while (tasks.isNotEmpty()) tasks.removeFirst().run()
        assertEquals(listOf(false), screen.stills)
        assertEquals(1, screen.shown.size)
        assertEquals(emptyList<Throwable>(), screen.failures)
    }

    /** The thirds of three wide leaves, one above the other in a tall picture. */
    private fun thirds(tilt: PhoneTilt, still: Boolean): Set<Int?> {
        val leaves = listOf(0.05f, 0.35f, 0.7f).map { LeafDetection(Box(0.1f, it, 0.9f, it + 0.17f), 0.9f) }
        val colors = IntArray(500 * 1_000) { (if ((it % 500 / 8 + it / 500 / 8) % 2 == 0) 0xff606060 else 0xffa0a0a0).toInt() }
        val image = StillImage(Bitmap.createBitmap(colors, 500, 1_000, Bitmap.Config.ARGB_8888), 0)
        val analyzer = analyzer(tilt)
        if (still) {
            video(LivePipeline(worker, worker, analyzer), start)
            val scaled = DetectorStill.of(image, analyzer.config)
            analyzer.judge(LivePipeline.StillJob(image, start, start, scaled), listOf(TileLeaves(scaled.tiles.frame, leaves)))
        } else {
            repeat(10) { analyzer.judge(Detected(image, start + it * 100L, leaves)) }
        }
        return analyzer.finish(LiveSessionReport("demo", 0L, 4, 0.0, 0)).frames.mapTo(mutableSetOf()) { it.band }
    }

    @Test
    fun aThirdNeedsAnUprightPhoneAndThePictureAsItIs() {
        val upright = PhoneTilt().apply { add(0f, 9.8f, 0f, start) }
        val down = PhoneTilt().apply { add(0f, 0f, 9.8f, start) }
        for (still in listOf(false, true)) {
            assertEquals("$still", setOf(0, 1, 2), thirds(upright, still))
            assertEquals("$still", setOf(null), thirds(down, still))
        }
    }
}
