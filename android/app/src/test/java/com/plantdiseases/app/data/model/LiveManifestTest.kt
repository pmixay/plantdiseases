package com.plantdiseases.app.data.model

import com.plantdiseases.app.util.AppJson
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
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

    @Test
    fun theTrackTemperatureIsOptionalAndLimited() {
        fun temperature(tuning: String) =
            AppJson.decodeFromString<LiveManifest>("""{"available":true$tuning}""").trackTemperature
        assertEquals(1f, temperature(""), 0f)
        assertEquals(1f, temperature(""","tuning":null"""), 0f)
        assertEquals(1f, temperature(""","tuning":{}"""), 0f)
        assertEquals(1.7f, temperature(""","tuning":{"track_temperature":1.7}"""), 0f)
        assertEquals(0.5f, temperature(""","tuning":{"track_temperature":0.5}"""), 0f)
        assertEquals(5f, temperature(""","tuning":{"track_temperature":5}"""), 0f)
        for (wrong in listOf("0.49", "5.01", "0", "-1", "null")) {
            assertEquals(wrong, 1f, temperature(""","tuning":{"track_temperature":$wrong}"""), 0f)
        }
    }

    @Test
    fun realLive3ManifestAndClassesSidecarParseAndExposeBothGraphs() {
        val realManifest = AppJson.decodeFromString<LiveManifest>(REAL_MANIFEST)
        val realClasses = AppJson.parseToJsonElement(REAL_CLASSES).jsonObject

        assertEquals(true, realManifest.available)
        assertEquals("2.7.6", realManifest.version)
        assertEquals(1, realManifest.bundleSchemaVersion)
        assertEquals(setOf("320", "640"), realManifest.models.keys)
        assertEquals(realClasses, realManifest.models.getValue("640").classes)
        assertEquals(
            320,
            realManifest.modelFor(320)?.classes?.getValue("training")
                ?.jsonObject?.getValue("img_size")?.jsonPrimitive?.int,
        )
        assertEquals(
            640,
            realManifest.modelFor(640)?.classes?.getValue("training")
                ?.jsonObject?.getValue("img_size")?.jsonPrimitive?.int,
        )
    }

    private companion object {
        const val REAL_MANIFEST = """
{
  "available": true,
  "bundle_schema_version": 1,
  "bundle_sha256": "8c997c86eb241bed6806ce96cb29a0ff1ded248caa639c9791cb03c139a3732e",
  "classes": {
    "class_names": [
      "plant_leaf"
    ],
    "detector": {
      "max_detections": 32,
      "nms_iou_threshold": 0.5,
      "score_threshold": 0.35
    },
    "detector_classes": [
      "plant_leaf"
    ],
    "graph_sha256": {
      "320": "e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
      "640": "8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d"
    },
    "inference": {
      "layout": "NHWC",
      "letterbox": {
        "padding": 114,
        "resize": "aspect_preserving_center"
      },
      "normalize_mean": [
        0.0,
        0.0,
        0.0
      ],
      "normalize_std": [
        1.0,
        1.0,
        1.0
      ],
      "output_semantics": "boxes_cxcywh_score_pixels"
    },
    "model_family": "live_detector",
    "model_version": "2.7.6",
    "training": {
      "img_size": 320,
      "input_sizes": [
        320,
        640
      ]
    }
  },
  "classes_sha256": "ce1531e7549f0d4762fdf8adfe496e8f38d876a806e881fe6bb5d30471a72357",
  "default_input_size": 320,
  "models": {
    "320": {
      "bundle_sha256": "8c997c86eb241bed6806ce96cb29a0ff1ded248caa639c9791cb03c139a3732e",
      "classes": {
        "class_names": [
          "plant_leaf"
        ],
        "detector": {
          "max_detections": 32,
          "nms_iou_threshold": 0.5,
          "score_threshold": 0.35
        },
        "detector_classes": [
          "plant_leaf"
        ],
        "graph_sha256": {
          "320": "e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
          "640": "8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d"
        },
        "inference": {
          "layout": "NHWC",
          "letterbox": {
            "padding": 114,
            "resize": "aspect_preserving_center"
          },
          "normalize_mean": [
            0.0,
            0.0,
            0.0
          ],
          "normalize_std": [
            1.0,
            1.0,
            1.0
          ],
          "output_semantics": "boxes_cxcywh_score_pixels"
        },
        "model_family": "live_detector",
        "model_version": "2.7.6",
        "training": {
          "img_size": 320,
          "input_sizes": [
            320,
            640
          ]
        }
      },
      "classes_sha256": "ce1531e7549f0d4762fdf8adfe496e8f38d876a806e881fe6bb5d30471a72357",
      "filename": "detector_320.tflite",
      "sha256": "e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
      "size_bytes": 12610168
    },
    "640": {
      "bundle_sha256": "0d943963020d8251208009896c05efdc00d1e3f37abd4b43bbfac785c120c64a",
      "classes": {
        "class_names": [
          "plant_leaf"
        ],
        "detector": {
          "max_detections": 32,
          "nms_iou_threshold": 0.5,
          "score_threshold": 0.35
        },
        "detector_classes": [
          "plant_leaf"
        ],
        "graph_sha256": {
          "320": "e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
          "640": "8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d"
        },
        "inference": {
          "layout": "NHWC",
          "letterbox": {
            "padding": 114,
            "resize": "aspect_preserving_center"
          },
          "normalize_mean": [
            0.0,
            0.0,
            0.0
          ],
          "normalize_std": [
            1.0,
            1.0,
            1.0
          ],
          "output_semantics": "boxes_cxcywh_score_pixels"
        },
        "model_family": "live_detector",
        "model_version": "2.7.6",
        "training": {
          "img_size": 640,
          "input_sizes": [
            320,
            640
          ]
        }
      },
      "classes_sha256": "f537c10a61bb25a46542dc2ada807817c4e79cd57934defc94d894f6d9f739ac",
      "filename": "detector_640.tflite",
      "sha256": "8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d",
      "size_bytes": 12685768
    }
  },
  "version": "2.7.6"
}
"""
        const val REAL_CLASSES = """
{
  "class_names": [
    "plant_leaf"
  ],
  "detector": {
    "max_detections": 32,
    "nms_iou_threshold": 0.5,
    "score_threshold": 0.35
  },
  "detector_classes": [
    "plant_leaf"
  ],
  "graph_sha256": {
    "320": "e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
    "640": "8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d"
  },
  "inference": {
    "layout": "NHWC",
    "letterbox": {
      "padding": 114,
      "resize": "aspect_preserving_center"
    },
    "normalize_mean": [
      0.0,
      0.0,
      0.0
    ],
    "normalize_std": [
      1.0,
      1.0,
      1.0
    ],
    "output_semantics": "boxes_cxcywh_score_pixels"
  },
  "model_family": "live_detector",
  "model_version": "2.7.6",
  "training": {
    "img_size": 640,
    "input_sizes": [
      320,
      640
    ]
  }
}
"""
    }
}
