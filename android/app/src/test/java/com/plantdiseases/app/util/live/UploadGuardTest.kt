package com.plantdiseases.app.util.live

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UploadGuardTest {
    private val box = Box(0.1f, 0.1f, 0.9f, 0.9f)
    private val quality = Quality(160, 50.0, 0.5f)
    private val photo = LeafPhoto(byteArrayOf(1), box, 1024, 768)

    @Test
    fun onlyAClearLeafPhotoWithinTheUploadLimitsPasses() {
        assertTrue(UploadGuard.accepts(photo, quality))
        assertTrue(UploadGuard.accepts(LeafPhoto(ByteArray(1024 * 1024), box, 1, 1024), quality))
        val broken = listOf(
            LeafPhoto(byteArrayOf(), box, 800, 600),
            LeafPhoto(ByteArray(1024 * 1024 + 1), box, 800, 600),
            LeafPhoto(byteArrayOf(1), box, 1025, 600),
            LeafPhoto(byteArrayOf(1), box, 600, 1025),
            LeafPhoto(byteArrayOf(1), box.copy(right = 0.05f), 800, 600),
            LeafPhoto(byteArrayOf(1), box.copy(top = Float.NaN), 800, 600),
        )
        for (wrong in broken) assertFalse(UploadGuard.accepts(wrong, quality))
    }

    @Test
    fun thePhotographedFrameMustBeLargeSharpAndWellLit() {
        assertFalse(UploadGuard.accepts(photo, quality.copy(cropShortSidePx = 159)))
        assertFalse(UploadGuard.accepts(photo, quality.copy(blurVariance = 49.9)))
        assertFalse(UploadGuard.accepts(photo, quality.copy(exposure = 0.1f)))
        assertFalse(UploadGuard.accepts(photo, quality.copy(exposure = 0.95f)))
    }
}
