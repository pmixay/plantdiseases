package com.plantdiseases.app.util.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArDepthSnapshotTest {
    private val centre = Box(0.4f, 0.4f, 0.6f, 0.6f)
    private val left = Box(0.1f, 0.4f, 0.3f, 0.6f)
    private val initial = LeafDetection(centre, 0.95f)

    /** A wall of feature points one metre away, and a camera that may stand beside the middle. */
    private fun depth(cameraX: Float = 0f): ArDepthSnapshot {
        val points = ArrayList<Float>()
        for (row in -25..25) {
            for (column in -25..25) {
                points += listOf(column * 0.02f, row * 0.02f, -1f, 0.9f)
            }
        }
        return snapshot(cameraX, points.toFloatArray())
    }

    private fun snapshot(cameraX: Float, points: FloatArray) = ArDepthSnapshot(
        ArCameraView(0L, ArViews.pose(cameraX, 0f, 0f), 1f, 1f, 0.5f, 0.5f),
        points,
    )

    @Test
    fun aLeafIsWhereItsFeaturePointsAre() {
        val camera = depth()
        val point = checkNotNull(camera.position(left))
        assertTrue(point.distanceTo(ArWorldPoint(-0.3f, 0f, -1f)) < 0.001f)
        assertTrue(camera.reprojectsInside(point, left))
        assertFalse(camera.reprojectsInside(point, centre))
        assertFalse(camera.reprojectsInside(point.copy(z = 1f), left))
        assertEquals(1f, checkNotNull(camera.relativePose(ArWorldPoint(0f, 0f, -1f))).distanceMeters, 0.001f)
    }

    @Test
    fun mixedMissingAndDoubtfulPointsCannotSeedALocation() {
        assertNull(snapshot(0f, FloatArray(0)).position(centre))
        val two = floatArrayOf(0f, 0f, -1f, 0.9f, 0.01f, 0f, -1f, 0.9f)
        assertNull(snapshot(0f, two).position(centre))
        val third = floatArrayOf(0f, 0.01f, -1f, 0.9f)
        assertNotNull(snapshot(0f, two + third).position(centre))
        val behind = FloatArray(12) { i -> (two + third)[i] * if (i % 4 == 3) 1f else 1.4f }
        assertNull(snapshot(0f, two + third + behind).position(centre))
        assertNull(snapshot(0f, two + third.copyOf().also { it[3] = 0.05f }).position(centre))
        assertNull(snapshot(0f, two + third.copyOf().also { it[2] = 1f }).position(centre))
    }

    private fun stableTrack() = LeafTracker().apply {
        update(listOf(initial), 0L, depth = depth())
        update(listOf(initial), 100L, depth = depth())
        assertTrue(update(emptyList(), 1500L, depth = depth()).isEmpty())
    }

    @Test
    fun twoDepthObservationsRecoverTheSameIdAfterCameraMotionAndOcclusion() {
        val seenAgain = stableTrack().update(listOf(LeafDetection(left, 0.9f)), 2_000L, depth = depth(0.3f))
        assertEquals(1, seenAgain.single().id)
        assertTrue(checkNotNull(seenAgain.single().world).distanceTo(ArWorldPoint(0f, 0f, -1f)) < 0.001f)
    }

    @Test
    fun aRescanDoesNotPredictAnotherJumpWhenDepthDropsOut() {
        val tracker = stableTrack()
        val seen = LeafDetection(Box(0.14f, 0.4f, 0.26f, 0.6f), 0.9f)
        tracker.update(listOf(seen), 1_600L, depth = depth(0.3f))
        val neighbour = seen.copy(box = seen.box.shifted(-0.05f, 0f))
        val pair = tracker.update(listOf(neighbour, seen), 1_850L)
        assertEquals(seen.box, pair.single { it.id == 1 }.box)
    }

    @Test
    fun lostDepthExpiredOrAmbiguousTracksCannotBeReused() {
        assertEquals(2, stableTrack().update(listOf(initial), 2_000L, depth = null).single().id)
        assertEquals(2, stableTrack().update(listOf(initial), 5_100L, depth = depth()).single().id)
        assertEquals(2, stableTrack().update(listOf(initial), 2_000L, depth = depth(0.3f)).single().id)
        assertTrue(stableTrack().update(listOf(initial.copy(score = 0.3f)), 2_000L, depth = depth()).isEmpty())
        val pair = listOf(initial, initial.copy(box = centre.copy(left = 0.41f)))
        assertFalse(stableTrack().update(pair, 2_000L, depth = depth()).any { it.id == 1 })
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
