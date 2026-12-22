package com.plantdiseases.app.util.live

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import androidx.test.core.app.ApplicationProvider
import com.google.ai.edge.litert.Accelerator
import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class DetectorSelectionTest {
    private val config = DetectorConfig(32, FloatArray(3), FloatArray(3) { 1f }, "test", 0.35f, 0.5f, 2)
    private val row = floatArrayOf(8f, 8f, 6f, 6f, 0.8f)
    private val other = floatArrayOf(21f, 21f, 8f, 8f, 0.8f)

    @Test
    fun parityChecksEveryScoreAndMatchesKeptBoxesOneToOneIgnoringOrder() {
        val reference = row + other
        assertTrue(DetectorSelection.agrees(reference, other + row, config))
        assertTrue(DetectorSelection.agrees(row, row.clone().apply { this[4] += 0.009f }, config))
        assertFalse(DetectorSelection.agrees(row, row.clone().apply { this[4] += 0.011f }, config))
        assertFalse(DetectorSelection.agrees(row, other, config))
        assertFalse(DetectorSelection.agrees(row, other.clone().apply { this[0] = Float.NaN }, config))
        assertFalse(DetectorSelection.agrees(reference, row + row, config))
        val weak = row.clone().apply { this[4] = 0.349f }
        assertFalse(DetectorSelection.agrees(weak, weak.clone().apply { this[4] = 0.351f }, config))
        assertFalse(DetectorSelection.agrees(weak, weak.clone().apply { this[4] = 0.3f }, config))
        assertFalse(DetectorSelection.agrees(weak, reference, config))
    }

    @Test
    fun eachRegionAppliesItsOwnScoreAndCountLimitsAndClearsTheScratchList() {
        val nms = DetectorMath.RegionNms()
        val box = DetectorMath.letterbox(32, 32, 32)
        val single = config.copy(maxDetections = 1)
        val first = nms.run(row + other, box, single)
        assertEquals(1, first.size)
        assertEquals(2, nms.run(row + other, box, config).size)
        assertTrue(nms.run(row, box, config.copy(scoreThreshold = 0.9f)).isEmpty())
    }

    private fun graph(sha: String) = DetectorGraph(
        LiveModelManager.InstalledBundle(32, File("test"), File("json"), sha, "classes", "pair", "v"),
        config,
        5,
        "small",
    )

    @Test
    fun twoDimensionalGraphsRequireReciprocalBindingsAndTheSameVersion() {
        val small = graph("small").copy(partnerSha = "large")
        val large = graph("large")
        assertTrue(small.matches(large))
        assertFalse(small.matches(graph("changed")))
        assertFalse(small.matches(large.copy(partnerSha = "stale")))
        assertFalse(small.matches(large.copy(bundle = large.bundle.copy(version = "new"))))
    }

    /** Works for the first [lasts] runs. A new graph takes one to check and three to warm up. */
    private class Fake(private val output: FloatArray, private val lasts: Int = Int.MAX_VALUE) : DetectorRunner {
        var calls = 0
        var closed = false

        override fun run(input: ByteBuffer): FloatArray {
            check(!closed)
            calls++
            check(calls <= lasts)
            return output
        }

        override fun close() {
            closed = true
        }
    }

    @Test
    fun cacheSuccessFailDuringFrameThenPermanentlySkipForThisGraphOnly() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("runtime", Context.MODE_PRIVATE)
        val opened = mutableListOf<Accelerator>()
        val probes = mutableListOf<Fake>()
        fun choose(sha: String) = DetectorSelection(prefs, graph("small"), graph(sha)) { _, target ->
            opened.add(target)
            Fake(row).also { probes.add(it) }
        }.also { assertTrue(it.advance()) }

        val first = choose("large")
        assertEquals(listOf(Accelerator.GPU, Accelerator.CPU), opened)
        assertEquals(Accelerator.GPU, first.target)
        assertEquals(4, probes.first().calls)
        assertEquals(1, probes.last().calls)
        assertTrue(probes.last().closed)
        first.close()
        opened.clear()
        val second = choose("large")
        assertEquals(listOf(Accelerator.GPU), opened)
        val cached = probes.last()
        assertEquals(3, cached.calls)
        val attempts = mutableListOf<String>()
        second.detect { graph, _ ->
            attempts.add(graph.bundle.modelSha256)
            if (second.target == Accelerator.GPU) throw UnsatisfiedLinkError("driver")
            emptyList<LeafDetection>()
        }
        assertTrue(cached.closed)
        assertEquals(listOf("large", "small", "small"), attempts)
        assertEquals(Accelerator.CPU, second.target)
        second.close()
        opened.clear()
        val third = choose("large")
        assertEquals(listOf(Accelerator.CPU), opened)
        assertEquals("gpu_cached_failure", third.fallbackReason)
        third.close()
        val changed = choose("different")
        assertEquals(Accelerator.GPU, changed.target)
        changed.close()
    }

    @Test
    fun aChangedSidecarRepeatsTheGpuProbeForTheSameGraph() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("sidecar", Context.MODE_PRIVATE)
        val large = graph("large")
        val runners = mutableListOf<Fake>()
        fun runWith(sidecar: String) {
            val fast = large.copy(bundle = large.bundle.copy(classesSha256 = sidecar))
            val selection = DetectorSelection(prefs, graph("small"), fast) { _, _ -> Fake(row).also { runners.add(it) } }
            assertTrue(selection.advance())
            selection.close()
        }
        runWith("a")
        runWith("a")
        runWith("b")
        assertEquals(listOf(4, 1, 3, 4, 1), runners.map { it.calls })
        assertTrue(runners.all { it.closed })
    }

    @Test
    fun aRetryOnCpuCountsAsOneFrameAndReleasesBothRunners() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("retry", Context.MODE_PRIVATE)
        val runners = mutableListOf<Fake>()
        val selection = DetectorSelection(prefs, graph("small"), graph("large")) { _, target ->
            Fake(row, if (target == Accelerator.GPU) 4 else Int.MAX_VALUE).also { runners.add(it) }
        }
        assertTrue(selection.advance())
        val detector = LeafDetector(selection)
        val bitmap = Bitmap.createBitmap(32, 32, Bitmap.Config.ARGB_8888)
        try {
            assertEquals(1, detector.detect(bitmap).size)
            assertEquals("cpu", detector.delegate)
            assertEquals(1, detector.timing.frameSamples.aggregate().count)
            assertEquals("two graphs on the GPU, each with its check on the CPU, then the CPU", 5, runners.size)
            assertTrue(runners.first().closed)
        } finally {
            detector.close()
            bitmap.recycle()
        }
        assertTrue(runners.all { it.closed })
    }

    @Test
    fun mismatchRejectsGpuAndCpuLoadFailureFailsClosed() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("mismatch", Context.MODE_PRIVATE)
        val selection = DetectorSelection(prefs, graph("cpu"), graph("fast")) { graph, target ->
            if (graph.bundle.modelSha256 == "cpu") error("bad file")
            Fake(if (target == Accelerator.CPU) row else other)
        }
        assertFalse(selection.advance())
        assertFalse(selection.advance())
    }

    @Test
    fun supportedGpuWinsBeforeCpu() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("gpu", Context.MODE_PRIVATE)
        val selection = DetectorSelection(prefs, graph("cpu"), graph("fast")) { _, _ -> Fake(row) }
        assertTrue(selection.advance())
        assertEquals(Accelerator.GPU, selection.target)
        selection.close()
    }

    @Test
    fun aGpuTooSlowForTheLargeGraphRunsTheSmallOneAndIsMeasuredAgainTheNextDay() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("slow", Context.MODE_PRIVATE)
        var time = 0L
        var today = 1_800_000_000_000L
        var runMs = 120L
        val opened = mutableListOf<String>()
        fun choose() = DetectorSelection(
            prefs,
            graph("small"),
            graph("large"),
            nanos = {
                time += runMs * 1_000_000
                time
            },
            wallClock = { today },
        ) { graph, target ->
            opened.add("${graph.bundle.modelSha256} $target")
            Fake(row)
        }.also { assertTrue(it.advance()) }

        val first = choose()
        assertEquals("small", first.graph.bundle.modelSha256)
        assertEquals(Accelerator.GPU, first.target)
        assertEquals("gpu_slow_640", first.fallbackReason)
        first.close()
        opened.clear()
        choose().close()
        assertEquals(listOf("small GPU"), opened)
        today += 25 * 60 * 60 * 1_000L
        runMs = 30L
        val later = choose()
        assertEquals("large", later.graph.bundle.modelSha256)
        assertEquals(null, later.fallbackReason)
        later.close()
    }

    @Test
    fun onePhotoNeedsNoGpuAndAFailedCpuGetsANewChance() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("photo", Context.MODE_PRIVATE)
        fun choose(works: Boolean) = DetectorSelection(prefs, graph("small"), null, gpu = false) { _, target ->
            assertEquals(Accelerator.CPU, target)
            check(works)
            Fake(row)
        }
        assertFalse(choose(works = false).advance())
        val next = choose(works = true)
        assertTrue(next.advance())
        assertTrue(next.usable)
        next.close()
        assertFalse(next.usable)
    }
}
