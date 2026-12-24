package com.plantdiseases.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** What a live scan route answers instead of a file while the server has no live bundle. */
@Serializable
data class LiveAvailability(
    @SerialName("available") val available: Boolean,
)
