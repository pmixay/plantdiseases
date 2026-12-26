package com.plantdiseases.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val SHA256 = Regex("^[a-f0-9]{64}$")

@Serializable
data class LiveManifest(
    @SerialName("available") val available: Boolean,
    @SerialName("version") val version: String = "",
    @SerialName("bundle_schema_version") val bundleSchemaVersion: Int = 0,
    @SerialName("models") val models: Map<String, LiveModelGraph> = emptyMap(),
    @SerialName("tuning") val tuning: LiveTuning? = null,
) {
    /** How much to soften the fused verdict of a leaf. 1 changes nothing. */
    val trackTemperature: Float
        get() = tuning?.trackTemperature?.takeIf { it in 0.5f..5f } ?: 1f

    /** How many photos of one leaf the server takes. One without the setting, as before it existed. */
    val views: Int
        get() = tuning?.views?.coerceIn(1, 3) ?: 1

    fun modelFor(size: Int): LiveModelGraph? {
        if (!available || bundleSchemaVersion != 1 || version.isBlank() || size !in setOf(320, 640)) return null
        if (models.keys != setOf("320", "640")) return null
        for ((key, model) in models) {
            val classes = model.classes
            val training = classes["training"] as? JsonObject ?: return null
            val graphs = classes["graph_sha256"] as? JsonObject ?: return null
            if (graphs.keys != models.keys ||
                models.any { (slot, graph) ->
                    (graphs[slot] as? JsonPrimitive)?.content?.lowercase() != graph.sha256
                }
            ) {
                return null
            }
            if (model.sizeBytes !in 1..64L * 1024 * 1024 ||
                model.filename != "detector_$key.tflite" ||
                classes["model_version"] != JsonPrimitive(version) ||
                training["img_size"] != JsonPrimitive(key.toInt()) ||
                !listOf(model.sha256, model.classesSha256, model.bundleSha256).all(SHA256::matches)
            ) {
                return null
            }
        }
        return models[size.toString()]
    }
}

/** Server settings of a pass. They are not part of the model bundle. */
@Serializable
data class LiveTuning(
    @SerialName("track_temperature") val trackTemperature: Float? = null,
    @SerialName("views") val views: Int? = null,
)

@Serializable
data class LiveModelGraph(
    @SerialName("sha256") val sha256: String,
    @SerialName("size_bytes") val sizeBytes: Long,
    @SerialName("filename") val filename: String,
    @SerialName("classes_sha256") val classesSha256: String,
    @SerialName("bundle_sha256") val bundleSha256: String,
    @SerialName("classes") val classes: JsonObject,
)
