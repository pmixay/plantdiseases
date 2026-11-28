package com.plantdiseases.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// Wire models of the anonymous daily usage report, POST /api/usage/daily
// (docs/USAGE_METRICS.md section 2). Counts and coarse dimensions only: no
// account, installation, device or any other identifier is ever part of it.
// No field has a default, so the Ktor JSON (encodeDefaults = false) always
// writes every one of them.

/** On-device (Aqua) scans of one completed UTC day. */
@Serializable
data class UsageAquaDay(
    /** UTC date, `yyyy-MM-dd`. */
    @SerialName("day") val day: String,
    @SerialName("scans") val scans: Int,
    /** Rejected, not a plant or image quality. */
    @SerialName("abstained") val abstained: Int,
    /** Diagnosed scans per class id. */
    @SerialName("classes") val classes: Map<String, Int>,
)

/** /api/usage/daily request body, sent without any Authorization header. */
@Serializable
data class UsageDailyRequest(
    @SerialName("schema") val schema: Int,
    @SerialName("app_version") val appVersion: String,
    @SerialName("app_build") val appBuild: Int,
    @SerialName("android_api") val androidApi: Int,
    @SerialName("signed_in") val signedIn: Boolean,
    @SerialName("locale") val locale: String,
    @SerialName("first_in_week") val firstInWeek: Boolean,
    @SerialName("first_in_month") val firstInMonth: Boolean,
    @SerialName("active_days_7") val activeDays7: Int,
    @SerialName("active_days_28") val activeDays28: Int,
    @SerialName("opens_prev_day") val opensPrevDay: Int,
    @SerialName("install") val install: Boolean,
    @SerialName("aqua_days") val aquaDays: List<UsageAquaDay>,
)

/** /api/usage/daily response. `recorded` is false when the server's per-IP
 *  cap dropped the report; it still counts as delivered. */
@Serializable
data class UsageDailyResponse(
    @SerialName("ok") val ok: Boolean,
    @SerialName("recorded") val recorded: Boolean,
)
