package com.plantdiseases.app.util.live

import com.plantdiseases.app.data.model.LiveViews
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
    /** From how many sides the leaf was photographed for the server. */
    val sides: Int = 0,
    /** It had a place and lost it to a leaf that looked worse. */
    val replaced: Boolean = false,
    /** What the server's answer rests on when it judged several photos of the leaf. */
    @SerialName("server_views") val serverViews: LiveViews? = null,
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
    /** False when the pass was closed before it was finished: nothing was sent. */
    val covered: Boolean = false,
    @SerialName("frontier_status") val frontierStatus: String? = null,
    /** There is one kind of pass now. The value stays for readers of older reports. */
    @SerialName("scan_type") val scanType: String = "LEAF_BY_LEAF",
    /** How many leaves the pass waited for at its end. */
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
    /** Copying the visible planes of one camera image. Older builds converted it to RGB here. */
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
    /** Camera images per second that reached the motion estimate. In AR, new pictures drawn. */
    @SerialName("camera_fps") val cameraFps: Double? = null,
    @SerialName("ar_render_fps") val arRenderFps: Double? = null,
    @SerialName("updates_per_second") val updatesPerSecond: Double? = null,
    /** The visible part of one image, upright: width x height. */
    @SerialName("image_size") val imageSize: String? = null,
    @SerialName("prepare_p90_ms") val prepareP90Ms: Double? = null,
    /** How long a prepared image waited for the detector. */
    @SerialName("wait_mean_ms") val waitMs: Double? = null,
    /** Tracking, crops, classifier and photos of one update. */
    @SerialName("judge_mean_ms") val judgeMs: Double? = null,
    @SerialName("judge_p90_ms") val judgeP90Ms: Double? = null,
    /** From the camera image to its boxes on screen. */
    @SerialName("latency_mean_ms") val latencyMs: Double? = null,
    @SerialName("latency_p90_ms") val latencyP90Ms: Double? = null,
    @SerialName("motion_mean_ms") val motionMs: Double? = null,
    @SerialName("motion_p90_ms") val motionP90Ms: Double? = null,
    /** Full-resolution photos asked for, and those whose leaves were judged. */
    val stills: Int = 0,
    @SerialName("stills_used") val stillsUsed: Int = 0,
    @SerialName("still_mean_ms") val stillMs: Double? = null,
    @SerialName("still_size") val stillSize: String? = null,
    /** From the start of the pass. All of them include the time to open the camera. */
    @SerialName("first_image_ms") val firstImageMs: Long? = null,
    @SerialName("models_ready_ms") val modelsReadyMs: Long? = null,
    @SerialName("first_box_ms") val firstBoxMs: Long? = null,
    @SerialName("first_leaf_ms") val firstLeafMs: Long? = null,
    /** The correction applied to the probabilities in [tracks]. 1 changed nothing. */
    @SerialName("track_temperature") val trackTemperature: Float = 1f,
    /** From how many sides the pass wanted each leaf. */
    @SerialName("sides_target") val sidesTarget: Int = 1,
    /** Leaves the classifier gave an opinion on, with a place or not. */
    @SerialName("judged_leaves") val judgedLeaves: Int = 0,
    /** Places given to a more suspicious leaf. */
    val swaps: Int = 0,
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
