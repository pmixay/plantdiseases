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
        assertEquals(1.0, json.getValue("track_temperature").jsonPrimitive.double, 0.0)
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
            detectorFrames = 4,
            viewsPerTrack = listOf(0, 0, 2, 0, 0),
            sampleTarget = 8,
            tracks = listOf(track, track.copy(id = 2, confirmedClass = null)),
        )
        val json = Json.parseToJsonElement(session.toJson()).jsonObject
        assertEquals(5.0, json.getValue("fps").jsonPrimitive.double, 0.0)
        assertEquals(0.5, json.getValue("new_ids_per_frame").jsonPrimitive.double, 0.0)
        assertEquals("[0,0,2,0,0]", json.getValue("views_per_track").toString())
        assertEquals(
            setOf(
                "scan_type", "sample_target",
                "new_ids_per_frame", "views_per_track", "detector_frames", "tiled_frames", "tiled_ms",
                "full_only_ms", "prepare_ms", "runner_ms", "crop_checks", "small_crops", "aqua_calls",
                "device_model", "elapsed_ms", "frames", "mean_analysis_ms", "thermal_status", "input_size",
                "detector_ms", "aqua_ms", "total_tracks", "tracks", "delegate", "model_version",
                "completed", "ar_sectors", "peak_memory_mb", "covered", "frontier_status", "inference", "fps",
                "achieved_fps", "convert_mean_ms", "convert_p90_ms", "detect_inference_mean_ms",
                "detect_inference_p90_ms", "detect_frame_mean_ms", "detect_frame_p90_ms", "decode_nms_mean_ms",
                "decode_nms_p90_ms", "tracker_mean_ms", "tracker_p90_ms", "aqua_crop_mean_ms", "aqua_crop_p90_ms",
                "aqua_inference_mean_ms", "aqua_inference_p90_ms", "aqua_frame_mean_ms", "aqua_frame_p90_ms",
                "jpeg_mean_ms", "jpeg_p90_ms", "detector_accelerator", "aqua_accelerator", "fallback_reason",
                "xnnpack_threads", "thermal_start", "thermal_end",
                "camera_fps", "ar_render_fps", "updates_per_second", "image_size", "prepare_p90_ms", "wait_mean_ms",
                "judge_mean_ms", "judge_p90_ms", "track_temperature", "latency_mean_ms", "latency_p90_ms", "motion_mean_ms", "motion_p90_ms",
                "stills", "stills_used", "still_mean_ms", "still_size",
                "first_image_ms", "models_ready_ms", "first_box_ms", "first_leaf_ms",
                "sides_target", "judged_leaves", "swaps",
            ),
            json.keys,
        )
        val tracks = json.getValue("tracks").jsonArray
        assertEquals(
            setOf(
                "id", "state", "views", "probabilities", "confirmed_class", "audit", "frontier",
                "sides", "replaced", "server_views",
            ),
            tracks[0].jsonObject.keys,
        )
        assertEquals(JsonNull, tracks[1].jsonObject.getValue("confirmed_class"))
        val decoded = Json.decodeFromString<LiveSessionReport>(session.toJson())
        assertEquals(session, decoded)
        assertTrue(decoded.inference)
        assertFalse(base.inference)
    }
}
