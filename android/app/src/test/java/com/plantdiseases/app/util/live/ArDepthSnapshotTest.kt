package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArDepthSnapshotTest {
    private val centre = Box(0.4f, 0.4f, 0.6f, 0.6f)
    private val left = Box(0.1f, 0.4f, 0.3f, 0.6f)
    private val initial = LeafDetection(centre, 0.95f)

    private fun depth(
        cameraX: Float = 0f,
        rotation: Int = 0,
        values: ShortArray = ShortArray(10_000) { 1_000 },
    ) = ArDepthSnapshot(
        100,
        100,
        values,
        floatArrayOf(1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f, 0f, cameraX, 0f, 0f, 1f),
        floatArrayOf(1f, 1f, 0.5f, 0.5f),
        floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f),
        rotation,
    )

    @Test
    fun projectionsRoundTripThroughEveryBitmapRotationAndUseNegativeZ() {
        for (rotation in listOf(0, 90, 180, 270)) {
            val camera = depth(rotation = rotation)
            val point = checkNotNull(camera.position(left))
            assertEquals(-1f, point.z, 0.001f)
            assertTrue(camera.reprojectsInside(point, left))
            assertFalse(camera.reprojectsInside(point, centre))
            assertFalse(camera.reprojectsInside(point.copy(z = 1f), left))
            val (x, y) = checkNotNull(camera.project(point))
            assertEquals(0.2f, x, 0.001f)
            assertEquals(0.5f, y, 0.001f)
            assertNull(camera.project(point.copy(z = 1f)))
        }
    }

    @Test
    fun aViewFromAboveCarriesItsElevation() {
        val beside = checkNotNull(depth(0.3f).relativePose(ArWorldPoint(0f, 0f, -0.4f)))
        assertEquals(0f, beside.elevationDegrees, 0.01f)
        assertEquals(0.5f, beside.distanceMeters, 0.001f)
        val above = checkNotNull(depth().relativePose(ArWorldPoint(0f, -0.4f, -0.4f)))
        assertEquals(45f, above.elevationDegrees, 0.01f)
        assertTrue(above.leafRelative)
    }

    @Test
    fun mixedAndMissingDepthCannotSeedALocation() {
        val mixed = ShortArray(10_000) { if (it % 100 < 49) 900 else 1_400 }
        assertNull(depth(values = mixed).position(centre))
        assertNull(depth(values = ShortArray(10_000)).position(centre))
        assertNull(depth(values = ShortArray(10_000) { -1 }).position(centre))
    }

    @Test
    fun aSecondReadingAtTheSamePlaceMakesTheLocationStable() {
        val tracker = LeafTracker()
        assertFalse(tracker.update(listOf(initial), 0L, depth()).single().stableDepth)
        assertTrue(tracker.update(listOf(initial), 100L, depth()).single().stableDepth)
        assertFalse(tracker.update(listOf(initial), 200L, depth(values = ShortArray(10_000) { 1_030 })).single().stableDepth)
    }

    private fun stableTrack() = LeafTracker().apply {
        update(listOf(initial), 0L, depth())
        update(listOf(initial), 100L, depth())
        assertTrue(update(emptyList(), 1500L, depth()).isEmpty())
    }

    @Test
    fun twoDepthObservationsRecoverTheSameIdAfterCameraMotionAndOcclusion() {
        val seenAgain = stableTrack().update(listOf(LeafDetection(left, 0.9f)), 2_000L, depth(0.3f))
        assertEquals(1, seenAgain.single().id)
        assertTrue(checkNotNull(seenAgain.single().world).distanceTo(ArWorldPoint(0f, 0f, -1f)) < 0.001f)
    }

    @Test
    fun aRescanDoesNotPredictAnotherJumpWhenDepthDropsOut() {
        val tracker = stableTrack()
        val seen = LeafDetection(Box(0.14f, 0.4f, 0.26f, 0.6f), 0.9f)
        tracker.update(listOf(seen), 1_600L, depth(0.3f))
        val neighbour = seen.copy(box = seen.box.shifted(-0.05f, 0f))
        val pair = tracker.update(listOf(neighbour, seen), 1_850L)
        assertEquals(seen.box, pair.single { it.id == 1 }.box)
    }

    @Test
    fun lostDepthExpiredOrAmbiguousTracksCannotBeReused() {
        assertEquals(2, stableTrack().update(listOf(initial), 2_000L, null).single().id)
        assertEquals(2, stableTrack().update(listOf(initial), 5_100L, depth()).single().id)
        assertEquals(2, stableTrack().update(listOf(initial), 2_000L, depth(0.3f)).single().id)
        assertTrue(stableTrack().update(listOf(initial.copy(score = 0.3f)), 2_000L, depth()).isEmpty())
        val pair = listOf(initial, initial.copy(box = centre.copy(left = 0.41f)))
        assertFalse(stableTrack().update(pair, 2_000L, depth()).any { it.id == 1 })
    }

    @Test
    fun changingPoseReferenceAloneDoesNotCreateAnotherVote() {
        val ledger = EvidenceLedger()
        val p = mapOf("healthy" to 0.95f, "pests" to 0.05f)
        val q = Quality(300, 200.0, 0.5f)
        ledger.observe(1L, p, q, false, 1L, LeafPose(1f, 1f))
        ledger.observe(2L, p, q, false, 1L, LeafPose(55f, 1.5f, leafRelative = true))
        assertEquals(1, ledger.verdict.independentViews)
    }
}
