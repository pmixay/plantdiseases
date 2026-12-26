package com.plantdiseases.app.data.model

import com.plantdiseases.app.util.AppJson
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/**
 * What a saved live scan needs to rebuild its pages: the submitted leaves in
 * order, each with its target box and the server's answer. The performance
 * report is a separate file beside the photos, only for sharing.
 */
@Serializable
data class LiveScanRecord(
    @SerialName("version") val version: Int = VERSION,
    @SerialName("leaves") val leaves: List<LiveScanLeaf>,
) {
    fun toJson(): String = AppJson.encodeToString(this)

    companion object {
        const val VERSION = 1

        /** Null for damaged JSON or a version this build cannot read. */
        fun fromJson(json: String): LiveScanRecord? =
            runCatching { AppJson.decodeFromString<LiveScanRecord>(json) }.getOrNull()?.takeIf { it.version == VERSION }
    }
}

@Serializable
data class LiveScanLeaf(
    @SerialName("id") val id: Int,
    /** The target leaf in its photo, as fractions of width and height. */
    @SerialName("left") val left: Float,
    @SerialName("top") val top: Float,
    @SerialName("right") val right: Float,
    @SerialName("bottom") val bottom: Float,
    /** The review accepted [response] for this leaf. */
    @SerialName("confirmed") val confirmed: Boolean,
    @SerialName("response") val response: AnalysisResponse? = null,
    /** The third of the plant's collected leaves it sits in: 0 upper, 1 middle, 2 lower. Null when unknown. */
    @SerialName("band") val band: Int? = null,
    /** How many more photos of the leaf are saved, each from another side. */
    @SerialName("sides") val sides: Int = 0,
)
