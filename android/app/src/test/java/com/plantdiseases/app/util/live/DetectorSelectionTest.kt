package com.plantdiseases.app.util.live

import android.app.Application
import android.content.Context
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

    private class Fake(private val output: FloatArray) : DetectorRunner {
        var calls = 0
        var closed = false

        override fun run(input: ByteBuffer): FloatArray {
            check(!closed)
            calls++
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
            if (target == Accelerator.NPU) error("no provider")
            Fake(row).also { probes.add(it) }
        }.also { assertTrue(it.advance()) }

        val first = choose("large")
        assertEquals(listOf(Accelerator.NPU, Accelerator.GPU, Accelerator.CPU), opened)
        assertEquals(Accelerator.GPU, first.target)
        assertEquals(1, probes.first().calls)
        assertTrue(probes.last().closed)
        first.close()
        opened.clear()
        val second = choose("large")
        assertEquals(listOf(Accelerator.GPU), opened)
        val cached = probes.last()
        assertEquals(0, cached.calls)
        val attempts = mutableListOf<String>()
        second.detect { graph, _ ->
            attempts.add(graph.bundle.modelSha256)
            if (second.target == Accelerator.GPU) throw UnsatisfiedLinkError("driver")
            emptyList()
        }
        assertTrue(cached.closed)
        assertEquals(listOf("large", "small"), attempts)
        second.close()
        opened.clear()
        val third = choose("large")
        assertEquals(listOf(Accelerator.CPU), opened)
        third.close()
        val changed = choose("different")
        assertEquals(Accelerator.GPU, changed.target)
        changed.close()
    }

    @Test
    fun mismatchRejectsNpuAndGpuAndCpuLoadFailureFailsClosed() {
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
    fun supportedNpuWinsBeforeGpu() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val prefs = context.getSharedPreferences("npu", Context.MODE_PRIVATE)
        val selection = DetectorSelection(prefs, graph("cpu"), graph("fast")) { _, _ -> Fake(row) }
        assertTrue(selection.advance())
        assertEquals(Accelerator.NPU, selection.target)
        selection.close()
    }
}
