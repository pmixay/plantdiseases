package com.plantdiseases.app.util.live

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** The local vote is frozen before confirmation so an audit can measure disagreements. */
@Serializable
data class LiveTrackReport(
    val id: Int,
    val views: Int,
    val probabilities: Map<String, Float>,
    val state: LeafState,
    @SerialName("confirmed_class") val confirmedClass: String? = null,
    val audit: Boolean = false,
    /** The server answer for this leaf came from Frontier, not Gamma. */
    val frontier: Boolean = false,
)

/**
 * Explicit, image-free allowlist for a user-shared report. Never serialize the
 * API response, Android session, source frame or the ledger itself. Track IDs
 * start again at one each pass, and a human links repeat passes to a plant.
 */
@Serializable
data class LiveSessionReport(
    @SerialName("device_model") val deviceModel: String,
    @SerialName("elapsed_ms") val elapsedMs: Long,
    val frames: Int,
    @SerialName("mean_analysis_ms") val meanAnalysisMs: Double,
    @SerialName("thermal_status") val thermalStatus: Int,
    @SerialName("input_size") val inputSize: Int? = null,
    @SerialName("detector_ms") val detectorMs: Double? = null,
    @SerialName("aqua_ms") val aquaMs: Double? = null,
    @SerialName("total_tracks") val totalTracks: Int = 0,
    val tracks: List<LiveTrackReport> = emptyList(),
    val delegate: String = "none",
    @SerialName("model_version") val modelVersion: String? = null,
    val completed: Boolean = false,
    @SerialName("ar_sectors") val arSectors: Int? = null,
    @SerialName("peak_memory_mb") val peakMemoryMb: Int? = null,
    /** The pass reached its goal. [endReason] tells why the others ended. */
    val covered: Boolean = false,
    @SerialName("frontier_status") val frontierStatus: String? = null,
    @SerialName("scan_type") val scanType: ScanType = ScanType.LEAF_BY_LEAF,
    @SerialName("sample_target") val sampleTarget: Int? = null,
    @SerialName("detector_frames") val detectorFrames: Int = 0,
    @SerialName("tiled_frames") val tiledFrames: Int = 0,
    @SerialName("tiled_ms") val tiledMs: Double? = null,
    @SerialName("full_only_ms") val fullOnlyMs: Double? = null,
    @SerialName("prepare_ms") val prepareMs: Double? = null,
    @SerialName("runner_ms") val runnerMs: Double? = null,
    @SerialName("crop_checks") val cropChecks: Int = 0,
    @SerialName("small_crops") val smallCrops: Int = 0,
    @SerialName("aqua_calls") val aquaCalls: Int = 0,
    @SerialName("views_per_track") val viewsPerTrack: List<Int> = List(EvidenceLedger.MAX_VIEWS + 1) { 0 },
    @SerialName("convert_mean_ms") val convertMeanMs: Double? = null,
    @SerialName("convert_p90_ms") val convertP90Ms: Double? = null,
    @SerialName("detect_inference_mean_ms") val detectInferenceMeanMs: Double? = null,
    @SerialName("detect_inference_p90_ms") val detectInferenceP90Ms: Double? = null,
    @SerialName("detect_frame_mean_ms") val detectFrameMeanMs: Double? = null,
    @SerialName("detect_frame_p90_ms") val detectFrameP90Ms: Double? = null,
    @SerialName("decode_nms_mean_ms") val decodeNmsMeanMs: Double? = null,
    @SerialName("decode_nms_p90_ms") val decodeNmsP90Ms: Double? = null,
    @SerialName("tracker_mean_ms") val trackerMeanMs: Double? = null,
    @SerialName("tracker_p90_ms") val trackerP90Ms: Double? = null,
    @SerialName("aqua_crop_mean_ms") val aquaCropMeanMs: Double? = null,
    @SerialName("aqua_crop_p90_ms") val aquaCropP90Ms: Double? = null,
    @SerialName("aqua_inference_mean_ms") val aquaInferenceMeanMs: Double? = null,
    @SerialName("aqua_inference_p90_ms") val aquaInferenceP90Ms: Double? = null,
    @SerialName("aqua_frame_mean_ms") val aquaFrameMeanMs: Double? = null,
    @SerialName("aqua_frame_p90_ms") val aquaFrameP90Ms: Double? = null,
    @SerialName("jpeg_mean_ms") val jpegMeanMs: Double? = null,
    @SerialName("jpeg_p90_ms") val jpegP90Ms: Double? = null,
    @SerialName("detector_accelerator") val detectorAccelerator: String? = null,
    @SerialName("aqua_accelerator") val aquaAccelerator: String? = null,
    @SerialName("fallback_reason") val fallbackReason: String? = null,
    @SerialName("xnnpack_threads") val xnnpackThreads: Int? = null,
    @SerialName("thermal_start") val thermalStart: Float? = null,
    @SerialName("thermal_end") val thermalEnd: Float? = null,
    /** "covered", "idle", "time" or "user". Null when the pass was closed without an end. */
    @SerialName("end_reason") val endReason: String? = null,
    /** Leaves the pass gave up on: too small, blurred or refused by Aqua every time. */
    val skipped: Int = 0,
    /** The correction applied to the votes of this pass. A new fit has to undo it, so it is always written. */
    @SerialName("track_temperature") val trackTemperature: Float = 1f,
) {
    val inference: Boolean = inputSize != null

    // Elapsed time spans the first and last analysed frames, i.e. n - 1 intervals.
    val fps: Double = if (elapsedMs > 0) (frames - 1).coerceAtLeast(0) * 1000.0 / elapsedMs else 0.0

    @SerialName("achieved_fps")
    val achievedFps: Double = fps

    @SerialName("new_ids_per_frame")
    val newIdsPerFrame: Double = if (detectorFrames > 0) totalTracks.toDouble() / detectorFrames else 0.0

    fun toJson(): String = reportJson.encodeToString(this)
}

private val reportJson = Json { encodeDefaults = true }
