package com.plantdiseases.app.util.live

import com.plantdiseases.app.util.AppJson
import java.io.File
import java.nio.file.Files
import java.util.UUID
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveModelManagerTest {
    @Test
    fun cleanupPreservesTheCurrentAndPreviousGenerationAndTheOtherResolution() {
        val base = Files.createTempDirectory("live-slot-test").toFile()
        try {
            fun slot(size: Int, time: Long): File {
                val dir = File(base, "a".repeat(64) + "-" + UUID.randomUUID())
                check(dir.mkdir())
                File(dir, "detector_$size.tflite").writeBytes(byteArrayOf(1))
                check(dir.setLastModified(time))
                return dir
            }
            val current = slot(320, 1000)
            val older = slot(320, 2000)
            val previous = slot(320, 3000)
            val other = slot(640, 1000)
            LiveModelManager.pruneInactive(base, 320, current.name)
            assertFalse(older.exists())
            assertTrue(current.isDirectory)
            assertTrue(previous.isDirectory)
            assertTrue(other.isDirectory)
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun leftoversOfAnInterruptedInstallAreDroppedAndPublishedModelsStay() {
        val base = Files.createTempDirectory("live-slot-test").toFile()
        try {
            val slot = "a".repeat(64) + "-" + UUID.randomUUID()
            val published = File(base, slot).apply { check(mkdir()) }
            val leftover = File(base, ".$slot.tmp").apply { check(mkdir()) }
            File(leftover, "detector_640.tflite").writeBytes(byteArrayOf(1))
            LiveModelManager.dropLeftovers(base)
            assertFalse(leftover.exists())
            assertTrue(published.isDirectory)
            LiveModelManager.dropLeftovers(File(base, "missing"))
        } finally {
            base.deleteRecursively()
        }
    }

    @Test
    fun installedSidecarBindingsMustMatchTheActivePointer() {
        val bundle = LiveModelManager.InstalledBundle(
            inputSize = 320,
            modelFile = File("model"),
            classesFile = File("classes"),
            modelSha256 = "a".repeat(64),
            classesSha256 = "b".repeat(64),
            bundleSha256 = "c".repeat(64),
            version = "2.7.6",
        )
        val sidecar = AppJson.parseToJsonElement(
            """{"_model_sha256":"${bundle.modelSha256}","_classes_sha256":"${bundle.classesSha256}","_bundle_sha256":"${bundle.bundleSha256}","_model_version":"2.7.6"}""",
        ).jsonObject
        assertTrue(LiveModelManager.bindingsMatch(sidecar, bundle))
        val changed = JsonObject(
            sidecar.toMutableMap().apply { put("_bundle_sha256", JsonPrimitive("d".repeat(64))) },
        )
        assertFalse(LiveModelManager.bindingsMatch(changed, bundle))
        assertTrue(LiveModelManager.hasReservedBindings(sidecar))
        assertFalse(LiveModelManager.hasReservedBindings(JsonObject(emptyMap())))
    }
}
