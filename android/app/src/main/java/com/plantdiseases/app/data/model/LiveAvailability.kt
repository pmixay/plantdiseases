package com.plantdiseases.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Availability response shared by the admin-only live scan routes. */
@Serializable
data class LiveAvailability(
    @SerialName("available") val available: Boolean,
)
