package com.plantdiseases.app.util.live

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import androidx.test.core.app.ApplicationProvider
import com.google.ai.edge.litert.Accelerator
import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveFrameAnalyzerTest {
    /** Four leaves in the corners of every picture. */
    private val rows = listOf(8f to 8f, 24f to 8f, 8f to 24f, 24f to 24f).flatMap { (x, y) -> listOf(x, y, 6f, 6f, 0.9f) }.toFloatArray()

    private inner class Corners : DetectorRunner {
        override fun run(input: ByteBuffer): FloatArray = rows
        override fun close() = Unit
    }

    private fun graph(sha: String) = DetectorGraph(
        LiveModelManager.InstalledBundle(32, File("test"), File("json"), sha, "classes", "pair", "v"),
        DetectorConfig(32, FloatArray(3), FloatArray(3) { 1f }, "test", 0.35f, 0.5f, 10),
        rows.size,
        "small",
    )

    private fun looksPerUpdate(target: Accelerator): Int {
        val prefs = ApplicationProvider.getApplicationContext<Application>().getSharedPreferences("$target", Context.MODE_PRIVATE)
        val selection = DetectorSelection(prefs, graph("small"), graph("large").takeIf { target == Accelerator.GPU }) { _, _ -> Corners() }
        assertTrue(selection.advance())
        assertEquals(target, selection.target)
        val detector = LeafDetector(selection)
        val analyzer = LiveFrameAnalyzer(detector, null, 1f)
        val image = Bitmap.createBitmap(320, 320, Bitmap.Config.ARGB_8888)
        try {
            val frame = analyzer.analyze(image, 0L, pixels = IntArray(320 * 320))
            assertTrue(frame.leaves.size >= 4)
            val report = analyzer.snapshot(LiveSessionReport("test", 0L, 1, 0.0, 0))
            assertEquals(frame.leaves.count { it.checking }, report.cropChecks)
            return report.cropChecks
        } finally {
            detector.close()
            image.recycle()
        }
    }

    @Test
    fun anAcceleratedDetectorLeavesTimeForOneMoreLook() {
        assertEquals(LiveTuning.INSPECTIONS, looksPerUpdate(Accelerator.CPU))
        assertEquals(LiveTuning.INSPECTIONS_FAST, looksPerUpdate(Accelerator.GPU))
    }
}
