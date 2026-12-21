package com.plantdiseases.app.util.live

import android.app.Application
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveSessionReportTest {
    private val base = LiveSessionReport("demo", 0L, 1, 0.25, 0)

    @Test
    fun cameraOnlyHasNoInferenceOrFpsSpike() {
        val json = Json.parseToJsonElement(base.toJson()).jsonObject
        assertEquals(0.0, json.getValue("fps").jsonPrimitive.double, 0.0)
        assertEquals("false", json.getValue("inference").jsonPrimitive.content)
        assertTrue(json.getValue("tracks").jsonArray.isEmpty())
        assertEquals(JsonNull, json.getValue("model_version"))
        assertEquals("LEAF_BY_LEAF", json.getValue("scan_type").jsonPrimitive.content)
        assertEquals(JsonNull, json.getValue("sample_target"))
    }

    @Test
    fun exportedFieldsPreserveOriginalVotesAndDistinguishAuditsFromMissingReplies() {
        val vector = mapOf("healthy" to 0.98f, "pests" to 0.02f)
        val track = LiveTrackReport(1, 2, vector, LeafState.HEALTHY, "pests", true)
        val session = base.copy(
            elapsedMs = 1000L,
            frames = 6,
            inputSize = 320,
            totalTracks = 2,
            scanType = ScanType.SAMPLE,
            sampleTarget = 12,
            tracks = listOf(track, track.copy(id = 2, confirmedClass = null)),
        )
        val json = Json.parseToJsonElement(session.toJson()).jsonObject
        assertEquals(5.0, json.getValue("fps").jsonPrimitive.double, 0.0)
        assertEquals(
            setOf(
                "scan_type", "sample_target",
                "device_model", "elapsed_ms", "frames", "mean_analysis_ms", "thermal_status", "input_size",
                "detector_ms", "aqua_ms", "total_tracks", "tracks", "delegate", "model_version",
                "completed", "ar_sectors", "peak_memory_mb", "covered", "frontier_status", "inference", "fps",
            ),
            json.keys,
        )
        val tracks = json.getValue("tracks").jsonArray
        assertEquals(setOf("id", "state", "views", "probabilities", "confirmed_class", "audit", "frontier"), tracks[0].jsonObject.keys)
        assertEquals(JsonNull, tracks[1].jsonObject.getValue("confirmed_class"))
        val decoded = Json.decodeFromString<LiveSessionReport>(session.toJson())
        assertEquals(session, decoded)
        assertTrue(decoded.inference)
        assertFalse(base.inference)
    }
}
