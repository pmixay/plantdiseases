package com.plantdiseases.app.data.model

import com.plantdiseases.app.util.AppJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LiveManifestTest {
    private val digest = "a".repeat(64)

    private fun graph(size: Int) = """
        {
          "sha256":"$digest","size_bytes":10,"filename":"detector_$size.tflite",
          "classes_sha256":"$digest","bundle_sha256":"$digest",
          "classes":{"model_version":"v1","training":{"img_size":$size},
                     "graph_sha256":{"320":"$digest","640":"$digest"}}
        }
    """.trimIndent()

    private val manifest = AppJson.decodeFromString<LiveManifest>(
        """
        {
          "available":true,"version":"v1","bundle_schema_version":1,
          "default_input_size":320,"models":{"320":${graph(320)},"640":${graph(640)}}
        }
        """.trimIndent(),
    )

    @Test
    fun onlyACompleteMatchingGraphIsEligibleToDownload() {
        val small = requireNotNull(manifest.modelFor(320))
        val large = requireNotNull(manifest.modelFor(640))
        assertEquals("detector_320.tflite", small.filename)
        assertEquals("detector_640.tflite", large.filename)
        assertNull(manifest.modelFor(480))
        assertNull(manifest.copy(version = "new").modelFor(320))
        assertNull(manifest.copy(bundleSchemaVersion = 2).modelFor(320))
        assertNull(manifest.copy(available = false).modelFor(320))
        assertNull(AppJson.decodeFromString<LiveManifest>("""{"available":false}""").modelFor(320))
        assertNull(manifest.copy(models = mapOf("320" to small)).modelFor(320))
        val mismatched = large.copy(sha256 = "b".repeat(64))
        assertNull(manifest.copy(models = manifest.models + ("640" to mismatched)).modelFor(320))
        for (invalid in listOf(
            small.copy(filename = large.filename),
            small.copy(classes = large.classes),
            small.copy(sha256 = ""),
            small.copy(bundleSha256 = "z".repeat(64)),
            small.copy(sizeBytes = 0),
            small.copy(sizeBytes = Long.MAX_VALUE),
        )) {
            assertNull(manifest.copy(models = manifest.models + ("320" to invalid)).modelFor(320))
        }
    }
}
