package com.plantdiseases.app.util.live

import android.app.Application
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Whole synthetic passes. The iPhone replays the same file, so both apps have to decide alike. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LivePassReplayTest {
    @Serializable
    private class Passes(val cases: List<Case>)

    @Serializable
    private class Case(
        val name: String,
        val inspections: Int,
        val taps: List<Tap>,
        val leaves: List<Leaf>,
        val updates: List<Updates>,
        val expected: Expected,
    )

    @Serializable
    private class Tap(val t: Long, val id: Int)

    @Serializable
    private class Leaf(val name: String, val states: List<State>) {
        /** A state holds until the next one starts. */
        fun at(time: Long) = states.last { it.from <= time }
    }

    @Serializable
    private class State(
        val from: Long,
        val box: List<Float>,
        val side: Int,
        val blur: Double,
        val light: Float,
        val abstained: Boolean,
        val probs: Map<String, Float>,
        val hash: Long,
        val pose: List<Float>?,
    ) {
        val area get() = Box(box[0], box[1], box[2], box[3])
        val look
            get() = LeafObservation(
                Quality(side, blur, light),
                probs,
                abstained,
                hash,
                pose?.let { (azimuth, elevation, distance) -> LeafPose(azimuth, distance, elevationDegrees = elevation) },
            )
    }

    @Serializable
    private class Updates(val from: Long, val to: Long, val every: Long, val visible: List<String>, val sector: Int?)

    @Serializable
    private data class Photo(val id: Int, val view: Int, val t: Long, val band: Int?)

    @Serializable
    private data class Expected(
        @SerialName("end_ms") val endMs: Long,
        @SerialName("end_reason") val endReason: String,
        val target: Int,
        val finished: Int,
        @SerialName("scan_type") val scanType: ScanType,
        @SerialName("settled_ms") val settledMs: Map<Int, Long>,
        val skipped: List<Int>,
        val selected: List<Photo>,
    )

    private fun replay(case: Case): Expected {
        val pass = LivePass().apply { inspections = case.inspections }
        val settled = sortedMapOf<Int, Long>()
        val skipped = sortedSetOf<Int>()
        val taps = ArrayDeque(case.taps)
        for (part in case.updates) {
            for (time in part.from..part.to step part.every) {
                while (taps.isNotEmpty() && taps.first().t <= time) pass.lock(taps.removeFirst().id)
                val leaves = part.visible.map { name -> case.leaves.first { it.name == name }.at(time) }
                val frame = pass.observe(
                    leaves.map { LeafDetection(it.area, 1f) },
                    time,
                    null,
                    part.sector,
                    { track -> leaves.first { it.area == track.box }.look },
                    { byteArrayOf(1) },
                )
                for (leaf in frame.leaves) {
                    if (leaf.settled) settled.putIfAbsent(leaf.id, time)
                    if (leaf.skipped) skipped.add(leaf.id) else skipped.remove(leaf.id)
                }
                val reason = frame.endReason ?: continue
                val review = pass.finish(LiveSessionReport("test", time, 1, 0.0, 0), reason)
                assertEquals(case.name, skipped.size, review.report.skipped)
                assertEquals(case.name, reason.name.lowercase(), review.report.endReason)
                assertEquals(case.name, review.frames.sortedBy { it.view }, review.frames)
                return Expected(
                    time,
                    reason.name,
                    frame.target,
                    frame.finishedLeaves,
                    frame.scanType,
                    settled,
                    skipped.toList(),
                    review.frames.map { Photo(it.id, it.view, it.timestampMs, it.band) }.sortedWith(compareBy({ it.view }, { it.id })),
                )
            }
        }
        error("${case.name}: the pass did not end")
    }

    @Test
    fun everySyntheticPassEndsAsTheRulesSay() {
        val text = checkNotNull(javaClass.getResourceAsStream("/live_pass.json")).bufferedReader().use { it.readText() }
        val passes = Json { ignoreUnknownKeys = true }.decodeFromString<Passes>(text)
        assertTrue(passes.cases.size >= 10)
        for (case in passes.cases) assertEquals(case.name, case.expected, replay(case))
    }
}
