package com.plantdiseases.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Results follow the submitted frame order. A disabled server returns available=false only. */
@Serializable
data class LiveConfirmation(
    @SerialName("available") val available: Boolean,
    @SerialName("results") val results: List<AnalysisResponse> = emptyList(),
)
