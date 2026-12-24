package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveFrontier
import com.plantdiseases.app.data.model.LiveFrontierFrame
import com.plantdiseases.app.data.model.TopKEntry
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LivePassTest {
    private val metrics = LiveSessionReport("test", 500L, 3, 5.0, 0, inputSize = 320, modelVersion = "fixture")
    private val pass = LivePass()
    private val quality = Quality(240, 200.0, 0.5f)
    private val tracks = listOf(
        LeafDetection(Box(0f, 0f, 0.5f, 1f), 1f),
        LeafDetection(Box(0.5f, 0f, 1f, 1f), 1f),
    )
    private val pests = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "pests") 1f else 0f }
    private val healthy = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "healthy") 1f else 0f }
    private val suspected = LeafObservation(quality, pests, false, 0L)
    private val region = DetectionRegion(x = 0, y = 0, width = 400, height = 600)
    private val answer = AnalysisResponse(
        requestedFamily = "gamma",
        verdictStatus = "accepted",
        classKey = "pests",
        diseaseName = "Pests",
        confidence = 1f,
        allProbs = pests,
        topK = listOf(TopKEntry("pests", 1f)),
        detection = Detection(
            isDiseased = true,
            imageWidth = 800,
            imageHeight = 600,
            primaryRegion = region,
            regions = listOf(region),
        ),
    )
    private val response = LiveConfirmation(true, listOf(answer, answer))

    private val dense = List(12) {
        val x = 0.05f + it % 4 * 0.22f
        val y = 0.08f + it / 4 * 0.3f
        LeafDetection(Box(x, y, x + 0.14f, y + 0.2f), 1f)
    }

    @Test
    fun lockedLeafGetsTheFirstSlotSurvivesOcclusionAndCountsOnceWithoutClearingItsFlag() {
        val initial = pass.observe(dense, 100L, { suspected }) { byteArrayOf(1) }
        val start = pass.snapshot(metrics)
        assertEquals(12, start.totalTracks)
        assertEquals(listOf(10, 2, 0, 0, 0), start.viewsPerTrack)
        val target = initial.leaves.last { !it.checking }.id
        pass.lock(target)
        val missed = pass.observe(dense.filterIndexed { index, _ -> index + 1 != target }, 300L, { suspected }) { byteArrayOf(2) }
        assertEquals(target, missed.lockedId)
        assertFalse(missed.justCaptured)
        assertFalse(missed.leaves.any { it.locked })
        val order = mutableListOf<Int>()
        val frame = pass.observe(dense.reversed(), 700L, {
            order.add(it.id)
            suspected
        }) { byteArrayOf(3) }
        assertEquals(2, order.size)
        assertEquals(target, order.first())
        val leaf = frame.leaves.single { it.locked }
        assertEquals(target, leaf.id)
        assertTrue(leaf.sampled && leaf.captured && leaf.primary && leaf.flagged)
        assertEquals(1, frame.finishedLeaves)
        assertEquals(8, frame.target)
        assertTrue(frame.justCaptured)
        assertNull(frame.endReason)
        val repeat = pass.observe(dense, 900L, { suspected }) { byteArrayOf(4) }
        assertFalse(repeat.justCaptured)
        assertEquals(1, repeat.finishedLeaves)
        pass.lock(null)
        val released = pass.observe(dense, 1_000L, { suspected }) { byteArrayOf(5) }
        assertNull(released.lockedId)
        assertTrue(released.leaves.none { it.locked })
        val result = pass.finish(metrics, EndReason.USER)
        assertEquals(target, result.frames.first().id)
        assertArrayEquals(byteArrayOf(3), result.frames.first().jpeg)
        assertEquals(12, result.report.totalTracks)
        assertEquals(listOf(9, 3, 0, 0, 0), result.report.viewsPerTrack)
        assertEquals(listOf(10, 2, 0, 0, 0), start.viewsPerTrack)
    }

    @Test
    fun captureRequiresACompleteApprovedLeafAndAnEncodedFrame() {
        val edge = dense.first().copy(box = dense.first().box.copy(left = 0f))
        val empty = LeafObservation(quality)
        pass.observe(listOf(edge), 1L, { empty }) { null }
        pass.lock(1)
        val clipped = pass.observe(listOf(edge), 100L, { suspected }) { error("clipped") }
        assertFalse(clipped.justCaptured)
        assertEquals(Hint.FIT_LEAF, clipped.hint)
        val unusable = listOf(
            empty,
            suspected.copy(abstained = true),
            suspected.copy(quality = quality.copy(blurVariance = 1.0)),
            suspected.copy(quality = quality.copy(cropShortSidePx = 159)),
        )
        unusable.forEachIndexed { index, observation ->
            val frame = pass.observe(dense.take(1), 200L + index * 100, { observation }) { error("unusable") }
            assertFalse(frame.justCaptured)
        }
        assertFalse(pass.observe(dense.take(1), 600L, { suspected }) { null }.justCaptured)
        assertTrue(pass.observe(dense.take(1), 700L, { suspected }) { byteArrayOf(7) }.justCaptured)
        val result = pass.finish(metrics, EndReason.USER)
        assertEquals(1, result.report.tracks.single().views)
        assertEquals(700L, result.frames.single().timestampMs)
    }

    @Test
    fun tappingAFinishedLeafOnlyChangesThePhotoAndDoesNotReopenTheVerdict() {
        val one = dense.take(1)
        val first = suspected.copy(probabilities = healthy, pose = LeafPose(0f, 1f))
        pass.observe(one, 0L, { first }) { byteArrayOf(1) }
        val done = pass.observe(one, 100L, { first.copy(pose = LeafPose(20f, 1f)) }) { byteArrayOf(2) }
        assertTrue(done.covered)
        pass.lock(1)
        val captured = pass.observe(one, 200L, { suspected.copy(pose = LeafPose(40f, 1f)) }) { byteArrayOf(3) }
        assertTrue(captured.justCaptured)
        assertTrue(captured.covered)
        val result = pass.finish(metrics, EndReason.USER)
        assertEquals(LeafState.HEALTHY, result.report.tracks.single().state)
        assertEquals(listOf(0, 0, 1, 0, 0), result.report.viewsPerTrack)
        assertArrayEquals(byteArrayOf(3), result.frames.first().jpeg)
        assertEquals(listOf(200L, 100L), result.frames.map { it.timestampMs })
    }

    @Test
    fun tapsCannotBypassSampleSpacingAndExpiredTracksStayInTheHistogram() {
        val empty = LeafObservation(quality)
        pass.observe(dense, 0L, { empty }) { null }
        fun capture(id: Int, time: Long): LiveFrame {
            pass.lock(id)
            return pass.observe(dense, time, { if (it.id == id) suspected else empty }) { byteArrayOf(1) }
        }
        assertEquals(1, capture(1, 100L).finishedLeaves)
        assertEquals(2, capture(2, 200L).finishedLeaves)
        assertEquals(2, capture(3, 300L).finishedLeaves)
        for (time in 900L..1_500L step 600L) assertEquals(2, capture(3, time).finishedLeaves)
        val eligible = capture(3, 1_700L)
        assertEquals(3, eligible.finishedLeaves)
        assertFalse(eligible.justCaptured)
        val expired = pass.observe(emptyList(), 3_600L, { error("no leaves") }) { null }
        assertNull(expired.lockedId)
        assertEquals(listOf(9, 3, 0, 0, 0), pass.finish(metrics, EndReason.USER).report.viewsPerTrack)
    }

    @Test
    fun tappingAPreviouslyIsolatedLeafKeepsTheBetterFrameAndItsOriginalBox() {
        val first = dense.take(1)
        val seen = suspected.copy(probabilities = healthy)
        pass.observe(first, 0L, { seen }) { byteArrayOf(1) }
        pass.lock(1)
        val moved = first.single().copy(box = first.single().box.shifted(0.01f, 0f))
        val frame = pass.observe(listOf(moved, dense[1]), 100L, { seen }) { byteArrayOf(2) }
        assertTrue(frame.justCaptured)
        assertNull(frame.endReason)
        val selected = pass.finish(metrics, EndReason.USER).frames.first()
        assertEquals(1, selected.id)
        assertEquals(0L, selected.timestampMs)
        assertEquals(first.single().box, selected.box)
        assertArrayEquals(byteArrayOf(1), selected.jpeg)
    }

    @Test
    fun aFailedCaptureKeepsTheOldJpegAndACompleteRetryCanReplaceAClippedOne() {
        val whole = dense.first()
        val edge = whole.copy(box = whole.box.copy(left = 0f))
        val first = suspected.copy(quality = quality.copy(cropShortSidePx = 320))
        fun attempt(scan: LivePass): LiveFrame {
            scan.observe(listOf(edge), 0L, { first }) { byteArrayOf(1) }
            scan.lock(1)
            return scan.observe(listOf(whole), 100L, { suspected }) { null }
        }
        assertFalse(attempt(pass).justCaptured)
        val previous = pass.finish(metrics, EndReason.USER).frames.single()
        assertEquals(0L, previous.timestampMs)
        assertEquals(edge.box, previous.box)
        assertArrayEquals(byteArrayOf(1), previous.jpeg)
        val retry = LivePass()
        attempt(retry)
        val frame = retry.observe(listOf(whole), 200L, { suspected }) { byteArrayOf(3) }
        assertTrue(frame.justCaptured)
        val selected = retry.finish(metrics, EndReason.USER).frames.single()
        assertEquals(200L, selected.timestampMs)
        assertEquals(whole.box, selected.box)
        assertArrayEquals(byteArrayOf(3), selected.jpeg)
    }

    @Test
    fun sampleCreditRetryCannotDowngradeTheSelectedPhoto() {
        val empty = LeafObservation(quality)
        pass.observe(dense, 0L, { empty }) { null }
        fun tap(id: Int, time: Long, view: LeafObservation): LiveFrame {
            pass.lock(id)
            return pass.observe(dense, time, { if (it.id == id) view else empty }) { byteArrayOf(id.toByte()) }
        }
        tap(1, 100L, suspected)
        tap(2, 200L, suspected)
        assertEquals(2, tap(3, 300L, suspected).finishedLeaves)
        for (time in 900L..1_500L step 600L) tap(3, time, empty)
        assertEquals(2, tap(3, 1_700L, empty).finishedLeaves)
        val worse = suspected.copy(quality = quality.copy(cropShortSidePx = 180))
        assertEquals(3, tap(3, 1_800L, worse).finishedLeaves)
        assertEquals(300L, pass.finish(metrics, EndReason.USER).frames.single { it.id == 3 }.timestampMs)
    }

    @Test
    fun switchingToSampleModeRequiresFreshEvidenceEvenForPreviouslyFinishedLeaves() {
        val few = dense.take(3)
        val seen = suspected.copy(probabilities = healthy, pose = LeafPose(0f, 1f))
        pass.observe(few, 0L, { seen }) { byteArrayOf(1) }
        pass.lock(1)
        val second = pass.observe(few, 100L, { seen.copy(pose = LeafPose(20f, 1f)) }) { byteArrayOf(2) }
        assertTrue(second.justCaptured)
        assertNull(second.endReason)
        pass.lock(null)
        val spike = pass.observe(dense, 200L, { LeafObservation(quality) }) { error("abstained") }
        assertEquals(ScanType.LEAF_BY_LEAF, spike.scanType)
        var frame = pass.observe(dense, 300L, { LeafObservation(quality) }) { error("abstained") }
        assertEquals(ScanType.SAMPLE, frame.scanType)
        assertEquals(0, frame.finishedLeaves)
        var time = 300L
        while (frame.endReason == null) {
            time += 100L
            frame = pass.observe(dense, time, { seen.copy(pose = LeafPose(time / 5f, 1f)) }) { byteArrayOf(3) }
        }
        assertEquals(EndReason.COVERED, frame.endReason)
        assertEquals(8, frame.finishedLeaves)
        // Eight leaves at two per 1.5 s need three waits.
        assertTrue(time in 4_900L..6_000L)
        val report = pass.finish(metrics, EndReason.COVERED).report
        assertEquals(8, report.sampleTarget)
        assertEquals("covered", report.endReason)
        assertTrue(report.covered)
    }

    @Test
    fun frameEncodesOnceAndOnlyTheOverlappingLeafIsConfirmedAfterExplicitRequest() {
        var encoded = 0
        val frame = pass.observe(tracks, 1L, { suspected }) { byteArrayOf((++encoded).toByte()) }
        assertEquals(1, encoded)
        assertNull(frame.endReason)
        assertEquals(Hint.SHOW_UNDERSIDE, frame.hint)
        assertTrue(frame.leaves.all { it.state == LeafState.UNSURE })
        val result = pass.finish(metrics, EndReason.USER)
        assertFalse(result.merge(response))
        assertEquals(listOf(1, 2), result.begin().map { it.id })
        assertTrue(result.begin().isEmpty())
        assertTrue(result.merge(response))
        assertFalse(result.merge(response))
        assertEquals(answer, result.answer(1))
        assertNull(result.answer(2))
        assertTrue(result.report.completed)
        assertEquals(2, result.report.totalTracks)
        assertEquals(listOf("pests", null), result.report.tracks.map { it.confirmedClass })
        assertTrue(result.report.tracks.all { it.state == LeafState.UNSURE && it.probabilities == pests })
    }

    @Test
    fun everyLeafOfOneFrameIsSentAsItsOwnPhoto() {
        val target = Box(0.1f, 0.1f, 0.9f, 0.9f)
        val scan = LivePass { box -> LeafPhoto(byteArrayOf(if (box.left < 0.5f) 1 else 2), target) }
        scan.observe(tracks, 1L, { suspected }) { byteArrayOf(9) }
        val review = scan.finish(metrics, EndReason.USER)
        assertEquals(setOf(1, 2), review.frames.map { it.jpeg.single().toInt() }.toSet())
        assertTrue(review.frames.all { it.box == target })
        assertArrayEquals(byteArrayOf(9), review.takePlant())
    }

    @Test
    fun aLeafPhotoKeepsANarrowMarginAndMarksItsTarget() {
        val middle = LiveFrameAnalyzer.leafCrop(Box(0.4f, 0.4f, 0.6f, 0.6f), 1000, 2000)
        assertEquals(380f, middle.left.toFloat(), 1f)
        assertEquals(620f, middle.right.toFloat(), 1f)
        assertEquals(760f, middle.top.toFloat(), 1f)
        assertEquals(1240f, middle.bottom.toFloat(), 1f)
        assertEquals(0.083f, middle.target.left, 0.01f)
        assertEquals(0.917f, middle.target.bottom, 0.01f)
        val whole = LiveFrameAnalyzer.leafCrop(Box(0f, 0f, 1f, 1f), 640, 480)
        assertEquals(Box(0f, 0f, 1f, 1f), whole.target)
        assertTrue(middle.target.valid && middle.target.width * middle.target.height >= 0.6f)
    }

    @Test
    fun missingModelAbstentionAndBadQualityNeverEncodeOrVote() {
        val unusable = listOf(
            LeafObservation(quality),
            suspected.copy(abstained = true),
            suspected.copy(quality = quality.copy(cropShortSidePx = 100)),
            suspected.copy(quality = quality.copy(blurVariance = 3.0)),
            suspected.copy(quality = quality.copy(exposure = 1f)),
        )
        unusable.forEachIndexed { index, observation ->
            val frame = pass.observe(tracks, index.toLong(), { observation }) { error("must stay image-free") }
            assertTrue(frame.leaves.all { it.state == LeafState.SCANNING })
        }
        val review = pass.finish(metrics, EndReason.USER)
        assertTrue(review.frames.isEmpty())
        assertTrue(review.begin().isEmpty())
        assertTrue(review.report.tracks.all { it.views == 0 })
    }

    @Test
    fun flagsKeepBothSlotsAndOccludedLeavesAreAbsentButAuditable() {
        val detections = (0..5).map { LeafDetection(Box(it / 6f, 0f, (it + 1) / 6f, 1f), 1f) }
        val ids = mutableListOf<Int>()
        repeat(3) { time ->
            pass.observe(detections, time.toLong(), {
                ids += it.id
                suspected
            }) { byteArrayOf(1) }
        }
        assertEquals(6, ids.size)
        assertEquals(2, ids.distinct().size)
        assertTrue(ids.distinct().size <= 2)
        assertTrue(pass.observe(emptyList(), 1200L, { error("no leaves") }) { null }.leaves.isEmpty())
        val result = pass.finish(metrics, EndReason.USER)
        assertEquals(6, result.report.tracks.size)
        assertTrue(result.frames.size <= 2)
    }

    @Test
    fun healthyAuditPreservesTheLocalDecisionAndItsBestFrameAcrossDisagreement() {
        val leaf = listOf(LeafDetection(Box(0.02f, 0.02f, 0.48f, 0.98f), 1f))
        val observation = suspected.copy(probabilities = healthy, quality = quality.copy(cropShortSidePx = 320))
        pass.observe(leaf, 100L, { observation }) { byteArrayOf(23) }
        val frame = pass.observe(leaf, 200L, { observation.copy(quality = quality, appearance = -1L) }) { byteArrayOf(24) }
        assertTrue(frame.covered)
        val result = pass.finish(metrics, EndReason.COVERED)
        // The photo from the other side only fills a free place.
        assertEquals(listOf(23, 24), result.begin().map { it.jpeg.single().toInt() })
        assertTrue(result.merge(LiveConfirmation(true, listOf(answer, answer))))
        val report = result.report.tracks.single()
        assertTrue(report.audit)
        assertEquals(LeafState.HEALTHY, report.state)
        assertEquals(healthy, report.probabilities)
        assertEquals("pests", report.confirmedClass)
    }

    @Test
    fun lateAndPartialRepliesCannotUpdateAnyTrack() {
        val outcomes = listOf(
            null,
            LiveConfirmation(false),
            LiveConfirmation(true, emptyList()),
            LiveConfirmation(true, listOf(answer)),
            LiveConfirmation(true, listOf(answer, answer, answer)),
            response,
        )
        for (outcome in outcomes) {
            val scan = LivePass()
            scan.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
            val result = scan.finish(metrics, EndReason.USER)
            result.begin()
            if (outcome === response) result.clear()
            assertFalse(result.merge(outcome))
            assertTrue(result.report.tracks.all { it.confirmedClass == null })
            assertTrue(result.begin().isEmpty())
        }
    }

    @Test
    fun singleLeafFrameIsPreferredForGammaEvenWithSlightlyLowerQuality() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        pass.observe(tracks.take(1), 2L, { suspected.copy(quality = quality.copy(cropShortSidePx = 200)) }) { byteArrayOf(2) }
        val review = pass.finish(metrics, EndReason.USER)
        assertArrayEquals(byteArrayOf(2), review.frames.single { it.id == 1 }.jpeg)
        assertArrayEquals(byteArrayOf(1), review.frames.single { it.id == 2 }.jpeg)
        assertEquals(1, review.report.tracks.first().views)
    }

    @Test
    fun plantOverviewTravelsWithThePassAndCanBeClaimedOnlyOnce() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val wide = listOf(
            LeafDetection(Box(0.1f, 0.1f, 0.35f, 0.4f), 1f),
            LeafDetection(Box(0.55f, 0.55f, 0.85f, 0.9f), 1f),
        )
        pass.observe(wide, 2_000L, { suspected }) { byteArrayOf(2) }
        val result = pass.finish(metrics, EndReason.USER)
        assertTrue(result.hasOverview)
        assertArrayEquals(byteArrayOf(2), result.takePlant())
        assertNull(result.takePlant())
        assertFalse(result.hasOverview)
        assertFalse(result.requested)
        assertTrue(result.begin().isNotEmpty())
    }

    @Test
    fun eachPassHasOneOperationIdSharedByBothUploads() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val first = pass.finish(metrics, EndReason.USER)
        val other = LivePass().also { it.observe(tracks, 1L, { suspected }) { byteArrayOf(1) } }.finish(metrics, EndReason.USER)
        assertEquals(first.passId, UUID.fromString(first.passId).toString())
        assertFalse(first.passId == other.passId)
        // Claiming the uploads does not change the id they are sent under.
        val id = first.passId
        first.begin()
        first.takePlant()
        assertEquals(id, first.passId)
    }

    @Test
    fun theReportSaysWhyThePassEndedAndWhetherItReachedItsGoal() {
        val frame = pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        assertNull(frame.endReason)
        assertEquals(2, frame.photos)
        assertEquals(0, frame.finishedLeaves)
        assertEquals(2, frame.flagged)
        val result = pass.finish(metrics, EndReason.USER)
        assertEquals("user", result.report.endReason)
        assertFalse(result.report.covered)
    }

    @Test
    fun threeAcceptedLooksSettleALeafButOnlyAnotherViewTurnsItGreen() {
        val seen = suspected.copy(probabilities = healthy)
        val frames = (0L..800L step 200L).map { time ->
            pass.observe(dense.take(2), time, { if (it.id == 1) seen else LeafObservation(quality) }) { byteArrayOf(1) }
        }
        fun leaf(index: Int) = frames[index].leaves.first()
        assertFalse(leaf(3).settled)
        assertTrue(leaf(4).settled)
        assertEquals(LeafState.SEEN, leaf(4).state)
        assertEquals(1, frames.last().finishedLeaves)
    }

    @Test
    fun theFirstLeavesInViewDoNotEndThePassBeforeTheNextOneArrives() {
        val seen = suspected.copy(probabilities = healthy)
        var frame = pass.observe(dense.take(1), 0L, { seen }) { byteArrayOf(1) }
        var time = 0L
        // A new leaf comes into view every second.
        while (frame.endReason == null) {
            time += 100L
            val visible = minOf(6, 1 + (time / 1_000L).toInt())
            frame = pass.observe(dense.take(visible), time, { seen }) { byteArrayOf(1) }
        }
        assertEquals(EndReason.COVERED, frame.endReason)
        assertEquals(6, frame.finishedLeaves)
        assertEquals(6, pass.finish(metrics, EndReason.COVERED).frames.count { it.view == 0 })
    }

    @Test
    fun whenNoLeafInViewCanBeJudgedTheHintKeepsSayingWhy() {
        val small = quality.copy(cropShortSidePx = 120)
        val causes = mapOf(
            suspected.copy(quality = small) to Hint.CLOSER,
            suspected.copy(quality = quality.copy(blurVariance = 10.0)) to Hint.HOLD_STILL,
            // The crop is good, so what Aqua refuses is no leaf.
            suspected.copy(abstained = true) to Hint.FIND_LEAVES,
        )
        for ((observation, hint) in causes) {
            val scan = LivePass()
            val frames = (0L..6_000L step 100L).map { time -> scan.observe(dense.take(2), time, { observation }) { error("no photo") } }
            assertTrue(frames.last().leaves.all { it.skipped })
            assertEquals(setOf(hint), frames.filter { frame -> frame.leaves.all { it.skipped } }.map { it.hint }.toSet())
        }
    }

    @Test
    fun aSkippedLeafDoesNotSpeakForTheOthers() {
        val far = suspected.copy(quality = quality.copy(cropShortSidePx = 120))
        val seen = suspected.copy(probabilities = healthy)
        // Leaf 1 is always too small. Leaf 2 never gets a photo, so it stays open.
        val frames = (0L..6_000L step 100L).map { time ->
            pass.observe(dense.take(2), time, { if (it.id == 1) far else seen }) { null }
        }
        val late = frames.filter { it.leaves.first().skipped }
        assertTrue(late.size > 20)
        assertEquals(setOf(Hint.KEEP_GOING), late.map { it.hint }.toSet())
    }

    @Test
    fun theTrackTemperatureReachesEveryLeafOfThePass() {
        val probabilities = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith {
            when (it) {
                "healthy" -> 0.98f
                "pests", "leaf_spot" -> 0.01f
                else -> 0f
            }
        }
        fun state(scan: LivePass): LeafState {
            val frames = (0L..100L step 100L).map { time ->
                val view = suspected.copy(probabilities = probabilities, pose = LeafPose(time / 5f, 1f))
                scan.observe(dense.take(1), time, { view }) { byteArrayOf(1) }
            }
            return frames.last().leaves.single().state
        }
        assertEquals(LeafState.HEALTHY, state(LivePass()))
        val softer = LivePass(temperature = 2f)
        assertEquals(LeafState.SEEN, state(softer))
        assertEquals(2f, softer.snapshot(metrics).trackTemperature)
        assertEquals(2f, softer.finish(metrics, EndReason.USER).report.trackTemperature)
        assertEquals(1f, pass.finish(metrics, EndReason.USER).report.trackTemperature)
    }

    @Test
    fun aPhotoThatFailsTheUploadGuardIsNeverKept() {
        val scan = LivePass { LeafPhoto(byteArrayOf(1), Box(0.1f, 0.1f, 0.9f, 0.9f), 1025, 700) }
        val last = (0L..3_000L step 200L).map { time -> scan.observe(tracks, time, { suspected }) { byteArrayOf(9) } }.last()
        assertEquals(0, last.photos)
        assertEquals(0, last.finishedLeaves)
        assertNull(last.endReason)
        val review = scan.finish(metrics, EndReason.USER)
        assertTrue(review.frames.isEmpty())
        assertFalse(review.hasOverview)
    }

    @Test
    fun aPauseKeepsThePhotosAndDoesNotEndThePass() {
        val seen = suspected.copy(probabilities = healthy)
        val before = pass.observe(dense.take(3), 0L, { seen }) { byteArrayOf(1) }
        assertEquals(2, before.photos)
        val after = pass.observe(dense.take(3), 60_000L, { seen }) { byteArrayOf(2) }
        assertNull(after.endReason)
        assertEquals(4, after.photos)
        assertEquals(setOf(4, 5, 6), after.leaves.map { it.id }.toSet())
    }

    @Test
    fun anAutomaticZoomStepKeepsTheLeavesAndTheirVotes() {
        // Far enough from the centre that the step moves it out of reach of an ordinary match.
        val leaf = LeafDetection(Box(0.12f, 0.12f, 0.2f, 0.2f), 1f)
        val seen = suspected.copy(probabilities = healthy, quality = quality.copy(cropShortSidePx = 200))
        pass.observe(listOf(leaf), 0L, { seen }) { byteArrayOf(1) }
        pass.rescale(1.25f)
        val larger = seen.copy(quality = quality.copy(cropShortSidePx = 250), appearance = -1L)
        val frame = pass.observe(listOf(leaf.copy(box = leaf.box.enlarged(1.25f))), 100L, { larger }) { byteArrayOf(2) }
        assertEquals(1, frame.leaves.single().id)
        assertEquals(LeafState.SEEN, frame.leaves.single().state)
        val result = pass.finish(metrics, EndReason.USER)
        assertEquals(listOf(0, 1, 0, 0, 0), result.report.viewsPerTrack)
        assertArrayEquals(byteArrayOf(2), result.frames.single().jpeg)
    }

    @Test
    fun aCheckedLeafKeepsItsMarkInSpaceWhenTheDetectorMissesIt() {
        val depth = ArDepthSnapshot(
            100,
            100,
            ShortArray(10_000) { 1_000 },
            FloatArray(16) { if (it % 5 == 0) 1f else 0f },
            floatArrayOf(1f, 1f, 0.5f, 0.5f),
            floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f),
            0,
        )
        val leaf = listOf(LeafDetection(Box(0.2f, 0.4f, 0.4f, 0.6f), 1f))
        fun observe(boxes: List<LeafDetection>, time: Long, space: ArDepthSnapshot?) = pass.observe(
            boxes,
            time,
            space,
            0,
            { suspected.copy(probabilities = healthy, pose = LeafPose(time / 5f, 1f, leafRelative = true)) },
            { byteArrayOf(1) },
        )
        assertTrue(observe(leaf, 0L, depth).marks.isEmpty())
        assertEquals(1, observe(leaf, 100L, depth).marks.size)
        val missed = observe(emptyList(), 200L, depth)
        assertTrue(missed.leaves.isEmpty())
        assertEquals(0.3f, missed.marks.single().x, 0.001f)
        assertEquals(0.5f, missed.marks.single().y, 0.001f)
        assertTrue(observe(emptyList(), 300L, null).marks.isEmpty())
        assertEquals(1, missed.angles)
    }

    @Test
    fun frontierAnswersConfirmAndAreMarkedInTheReport() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val result = pass.finish(metrics, EndReason.USER)
        assertTrue(result.begin().isNotEmpty())
        assertTrue(result.awaiting)
        val second = answer.copy(family = "frontier", requestedFamily = "frontier")
        val reply = LiveConfirmation(
            true,
            listOf(second, answer),
            LiveFrontier("ran", 1, listOf(LiveFrontierFrame(0, "pests", 0.5f, "accepted"))),
        )
        assertTrue(result.merge(reply))
        assertFalse(result.awaiting)
        assertEquals(second, result.answer(1))
        assertEquals("ran", result.report.frontierStatus)
        assertTrue(result.report.tracks.single { it.id == 1 }.frontier)
        assertFalse(result.report.tracks.single { it.id == 2 }.frontier)
    }

    @Test
    fun clearingReviewDropsBothUploads() {
        pass.observe(tracks, 1L, { suspected }) { byteArrayOf(1) }
        val result = pass.finish(metrics, EndReason.USER)
        assertTrue(result.hasOverview)
        result.clear()
        assertFalse(result.hasOverview)
        assertNull(result.takePlant())
        assertTrue(result.begin().isEmpty())
    }

    @Test
    fun tiledAppearanceUsesNeighbourContrastAcrossResolutions() {
        fun hash(scale: Int, reverse: Boolean): Long {
            val w = 9 * scale
            val h = 8 * scale
            val pixels = IntArray(w * h) {
                val x = it % w / scale
                (if (reverse) 8 - x else x) * 0x101010
            }
            return LiveFrameAnalyzer.differenceHash(pixels, w, h)
        }
        assertEquals(0L, hash(3, false))
        assertEquals(-1L, hash(3, true))
        assertEquals(hash(3, true), hash(5, true))
    }
}
