package com.plantdiseases.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Results follow the submitted frame order. A disabled server returns available=false only. */
@Serializable
data class LiveConfirmation(
    @SerialName("available") val available: Boolean,
    @SerialName("results") val results: List<AnalysisResponse> = emptyList(),
    /** The second opinion on the frames Gamma was least sure of. Absent from older servers. */
    @SerialName("frontier") val frontier: LiveFrontier? = null,
)

/**
 * One line of the streamed answer. [event] is `accepted`, `leaf`, `wait`,
 * `done` or `error`. A later `leaf` for the same [index] replaces the earlier
 * one. After an `error` with [retry] the same pass id may be sent again.
 */
@Serializable
data class LiveEvent(
    @SerialName("event") val event: String = "",
    @SerialName("frames") val frames: Int = 0,
    @SerialName("index") val index: Int = -1,
    @SerialName("result") val result: AnalysisResponse? = null,
    @SerialName("frontier") val frontier: LiveFrontier? = null,
    @SerialName("detail") val detail: String? = null,
    @SerialName("retry") val retry: Boolean = false,
)

/**
 * [status] is `ran`, `partial`, `failed`, `timeout`, `not_needed` or
 * `unavailable`. Each entry of [frames] names a result that now holds the
 * Frontier answer.
 */
@Serializable
data class LiveFrontier(
    @SerialName("status") val status: String = "",
    @SerialName("requested") val requested: Int = 0,
    @SerialName("frames") val frames: List<LiveFrontierFrame> = emptyList(),
)

@Serializable
data class LiveFrontierFrame(
    @SerialName("index") val index: Int,
    @SerialName("gamma_class") val gammaClass: String? = null,
    @SerialName("gamma_confidence") val gammaConfidence: Float? = null,
    @SerialName("gamma_verdict_status") val gammaVerdictStatus: String? = null,
)
