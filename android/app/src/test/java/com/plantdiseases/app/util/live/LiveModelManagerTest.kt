package com.plantdiseases.app.util.live

import java.io.File
import java.nio.file.Files
import java.util.UUID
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
}
