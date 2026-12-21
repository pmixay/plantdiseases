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
    /** False when the pass ended before the plant was fully covered: nothing was sent. */
    val covered: Boolean = false,
    @SerialName("frontier_status") val frontierStatus: String? = null,
    @SerialName("scan_type") val scanType: ScanType = ScanType.LEAF_BY_LEAF,
    @SerialName("sample_target") val sampleTarget: Int? = null,
) {
    val inference: Boolean = inputSize != null

    // Elapsed time spans the first and last analysed frames, i.e. n - 1 intervals.
    val fps: Double = if (elapsedMs > 0) (frames - 1).coerceAtLeast(0) * 1000.0 / elapsedMs else 0.0

    fun toJson(): String = reportJson.encodeToString(this)
}

private val reportJson = Json { encodeDefaults = true }
