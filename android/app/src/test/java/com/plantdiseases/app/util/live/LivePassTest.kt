package com.plantdiseases.app.util.live

import android.app.Application
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.CANONICAL_ANALYSIS_CLASS_KEYS
import com.plantdiseases.app.data.model.Detection
import com.plantdiseases.app.data.model.DetectionRegion
import com.plantdiseases.app.data.model.LiveConfirmation
import com.plantdiseases.app.data.model.LiveFrontier
import com.plantdiseases.app.data.model.LiveFrontierFrame
import com.plantdiseases.app.data.model.LiveViews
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
    private val target = Box(0.1f, 0.1f, 0.9f, 0.9f)
    private val pass = scan()
    private val quality = Quality(240, 200.0, 0.5f)
    private val pests = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "pests") 1f else 0f }
    private val healthy = CANONICAL_ANALYSIS_CLASS_KEYS.associateWith { if (it == "healthy") 1f else 0f }
    private val suspected = LeafObservation(quality, pests, false)
    private val fine = suspected.copy(probabilities = healthy)
    private val unclear = LeafObservation(quality)
    private val small = LeafObservation(quality.copy(cropShortSidePx = 120))
    private val region = DetectionRegion(x = 80, y = 60, width = 640, height = 480)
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

    /** Three rows of four leaves, numbered from the top left. */
    private val dense = List(12) {
        val x = 0.05f + it % 4 * 0.22f
        val y = 0.08f + it / 4 * 0.3f
        LeafDetection(Box(x, y, x + 0.14f, y + 0.2f), 1f)
    }

    /** The same leaves, each a little smaller than the one before, so they are looked at in this order. */
    private val ordered = dense.mapIndexed { index, leaf ->
        leaf.copy(box = leaf.box.copy(right = leaf.box.right - index * 0.003f))
    }
    private var photos = 0

    private fun scan(ar: Boolean = false, sides: Int = 1) =
        LivePass(ar, sides = sides) { photo(byteArrayOf((++photos).toByte())) }

    /** The camera around the plant, for every leaf alike. */
    private fun around(degrees: Float) = LeafPose(degrees, 1f)

    private fun leaning(risk: Float) = suspected.copy(probabilities = healthy + mapOf("healthy" to 1f - risk, "pests" to risk))

    private fun photo(jpeg: ByteArray, width: Int = 800, height: Int = 600) = LeafPhoto(jpeg, target, width, height)

    private fun LivePass.see(
        time: Long,
        leaves: List<LeafDetection>,
        shift: FrameShift? = FrameShift(),
        pose: LeafPose? = null,
        still: Boolean = false,
        upright: Boolean = true,
        look: (LeafTrack) -> LeafObservation = { suspected },
    ) = observe(LeafUpdate(leaves, time, shift, pose = pose, still = still, upright = upright), look) { byteArrayOf(99) }

    /** Updates every 100 ms from [from] to [to], until the pass ends. */
    private fun LivePass.watch(
        from: Long,
        to: Long,
        leaves: List<LeafDetection>,
        pose: LeafPose? = null,
        look: (LeafTrack) -> LeafObservation = { suspected },
    ): LiveFrame {
        var frame = see(from, leaves, pose = pose, look = look)
        var time = from + 100L
        while (time <= to && !frame.complete) {
            frame = see(time, leaves, pose = pose, look = look)
            time += 100L
        }
        return frame
    }

    @Test
    fun oneGoodLookCollectsALeafAndASmallPlantEndsByItself() {
        val one = dense.take(1)
        val first = pass.see(0L, one) { error("a detection seen once can be noise") }
        assertEquals(1, first.goal)
        assertTrue(first.collected.isEmpty())
        val second = pass.see(100L, one)
        assertEquals(1, second.newlyCollected)
        assertEquals(listOf(1), second.collected.map { it.id })
        assertFalse(second.collected.single().unclear)
        assertTrue(second.leaves.single().collected)
        // More leaves can still come into view, so the first one alone does not end the pass at once.
        assertFalse(second.complete)
        val done = pass.watch(200L, 5_000L, one)
        assertTrue(done.complete)
        assertEquals(4_100L, done.timestampMs)
        assertEquals(Hint.DONE, done.hint)
        assertNull(done.newlyCollected)
        val late = pass.see(4_200L, dense) { error("the pass is over") }
        assertTrue(late.complete)
        assertEquals(1, late.collected.size)
        val review = pass.finish(metrics)
        assertEquals(1, review.frames.size)
        assertEquals(1, review.report.sampleTarget)
        assertArrayEquals(byteArrayOf(99), review.takePlant())
    }

    @Test
    fun aLargePlantEndsWhenEightLeavesAreCollectedAndTheOthersHadALook() {
        val looked = mutableSetOf<Int>()
        val done = pass.watch(0L, 5_000L, dense) {
            looked += it.id
            fine
        }
        assertTrue(done.complete)
        assertEquals(8, done.goal)
        assertEquals(8, done.collected.size)
        // Two leaves in each update after the first one.
        assertEquals(600L, done.timestampMs)
        assertEquals(12, looked.size)
        val review = pass.finish(metrics)
        // Healthy leaves are sent too, every one with its own photo and box.
        assertEquals(8, review.frames.size)
        assertEquals(8, review.frames.map { it.jpeg.single() }.distinct().size)
        assertTrue(review.frames.all { it.audit && it.box == target })
        assertEquals(12, review.report.totalTracks)
    }

    @Test
    fun atMostFourPhotosComeFromOneThirdWhileOthersWait() {
        val top = List(8) {
            val x = 0.05f + it % 4 * 0.22f
            val y = 0.03f + it / 4 * 0.12f
            LeafDetection(Box(x, y, x + 0.14f, y + 0.1f), 1f)
        }
        val bottom = dense.takeLast(4)
        val done = pass.watch(0L, 5_000L, top + bottom)
        assertTrue(done.complete)
        assertEquals(4, done.collected.count { it.id <= 8 })
        val alone = scan().watch(0L, 5_000L, top)
        assertTrue(alone.complete)
        assertEquals(8, alone.collected.size)
    }

    @Test
    fun aLeafTheClassifierCannotJudgeIsCollectedAfterTwoGoodLooks() {
        val one = dense.take(1)
        pass.see(0L, one)
        assertNull(pass.see(100L, one) { unclear }.newlyCollected)
        val frame = pass.see(200L, one) { suspected.copy(abstained = true) }
        assertEquals(1, frame.newlyCollected)
        assertTrue(frame.collected.single().unclear)
        val clear = pass.see(1_000L, one)
        assertFalse(clear.collected.single().unclear)
        val review = pass.finish(metrics)
        assertEquals(1_000L, review.frames.single().timestampMs)
        assertEquals(1, review.report.tracks.single().views)
    }

    @Test
    fun aPhotoOfAnUnclearLeafCanStillBeConfirmed() {
        pass.watch(0L, 300L, dense.take(1)) { unclear }
        val review = pass.finish(metrics)
        assertEquals(0, review.report.tracks.single().views)
        assertFalse(review.begin().single().audit)
        assertTrue(review.merge(LiveConfirmation(true, listOf(answer))))
        assertEquals("pests", review.report.tracks.single().confirmedClass)
    }

    @Test
    fun badOrClippedLooksAreNeverCollectedAndTellWhy() {
        val edge = dense.first().copy(box = dense.first().box.copy(left = 0f))
        val clipped = pass.watch(0L, 2_000L, listOf(edge)) { error("clipped") }
        assertEquals(Hint.FIT_LEAF, clipped.hint)
        assertTrue(clipped.leaves.single().primary)
        assertFalse(clipped.complete)
        val problems = mapOf(
            Hint.CLOSER to small,
            Hint.HOLD_STILL to suspected.copy(quality = quality.copy(blurVariance = 1.0)),
            Hint.REDUCE_GLARE to suspected.copy(quality = quality.copy(exposure = 1f)),
        )
        for ((hint, look) in problems) {
            val scan = scan()
            val frame = scan.watch(0L, 2_000L, dense.take(1)) { look }
            assertEquals(hint, frame.hint)
            assertEquals(hint, frame.leaves.single().hint)
            assertTrue(frame.collected.isEmpty())
            assertTrue(scan.finish(metrics).frames.isEmpty())
        }
        assertEquals(0, photos)
    }

    @Test
    fun aLeafThatCannotBeCollectedStopsHoldingThePassBack() {
        val done = pass.watch(0L, 20_000L, dense.take(4)) { if (it.id == 4) small else suspected }
        assertTrue(done.complete)
        assertEquals(3, done.collected.size)
        assertTrue(done.timestampMs in 10_000L..11_000L)
    }

    @Test
    fun twoOfManyLeavesNeverEndThePassByThemselves() {
        val frame = pass.watch(0L, 30_000L, dense.take(5)) { if (it.id > 2) small else suspected }
        assertFalse(frame.complete)
        assertEquals(2, frame.collected.size)
        assertEquals(Hint.ZOOM_IN, frame.hint)
        // The button ends it with what is there.
        assertEquals(2, pass.finish(metrics).frames.size)
    }

    @Test
    fun aLeafCutByTheEdgeOnlyDelaysTheEnd() {
        val cut = LeafDetection(Box(0.7f, 0.7f, 0.99f, 0.999f), 1f)
        val done = pass.watch(0L, 20_000L, dense.take(3) + cut)
        assertTrue(done.complete)
        assertEquals(3, done.collected.size)
        assertTrue(done.timestampMs in 4_000L..5_000L)
    }

    @Test
    fun aTappedLeafGoesFirstAndLeadsTheUpload() {
        val start = pass.see(0L, dense)
        assertTrue(start.leaves.none { it.locked })
        pass.lock(12)
        val order = mutableListOf<Int>()
        val frame = pass.see(100L, dense) {
            order += it.id
            if (it.id == 12) fine else suspected
        }
        assertEquals(12, order.first())
        assertEquals(12, frame.lockedId)
        val leaf = frame.leaves.single { it.locked }
        assertTrue(leaf.id == 12 && leaf.collected)
        pass.lock(null)
        assertNull(pass.see(200L, dense).lockedId)
        assertEquals(12, pass.finish(metrics).frames.first().id)
    }

    @Test
    fun aTappedLeafKeepsOnePlaceUntilItCanBeTaken() {
        pass.see(0L, dense)
        pass.lock(6)
        val waiting = pass.watch(100L, 3_000L, dense) { if (it.id == 6) small else suspected }
        assertEquals(7, waiting.collected.size)
        assertFalse(waiting.complete)
        assertEquals(Hint.CLOSER, waiting.hint)
        assertEquals(6, waiting.leaves.single { it.primary }.id)
        val done = pass.see(3_100L, dense)
        assertTrue(done.complete)
        assertEquals(6, done.newlyCollected)
        assertEquals(6, pass.finish(metrics).frames.first().id)
    }

    @Test
    fun tappingACollectedLeafStillPutsItFirst() {
        pass.watch(0L, 400L, dense.take(3))
        pass.lock(3)
        pass.see(500L, dense.take(3))
        assertEquals(3, pass.finish(metrics).frames.first().id)
    }

    @Test
    fun aBetterViewReplacesThePhotoAndAWorseOneDoesNot() {
        val one = dense.take(1)
        val sharp = suspected.copy(quality = quality.copy(cropShortSidePx = 320))
        pass.see(0L, one)
        pass.see(100L, one)
        assertNull(pass.see(900L, one) { sharp }.newlyCollected)
        pass.see(1_700L, one)
        val selected = pass.finish(metrics).frames.single()
        assertEquals(900L, selected.timestampMs)
        assertArrayEquals(byteArrayOf(2), selected.jpeg)
        assertEquals(2, photos)
    }

    @Test
    fun aFailedPhotoLeavesNoVoteAndTheNextLookTriesAgain() {
        var ready = false
        val scan = LivePass { if (ready) photo(byteArrayOf(7)) else null }
        assertTrue(scan.watch(0L, 500L, dense.take(1)).collected.isEmpty())
        assertEquals(0, scan.snapshot(metrics).viewsPerTrack[1])
        ready = true
        assertEquals(1, scan.see(600L, dense.take(1)).newlyCollected)
        assertArrayEquals(byteArrayOf(7), scan.finish(metrics).frames.single().jpeg)
    }

    @Test
    fun aPhotoTheServerWouldNotTakeIsNeverUploaded() {
        val refused = listOf(
            photo(byteArrayOf()),
            photo(ByteArray(LiveCandidates.MAX_PHOTO_BYTES + 1)),
            photo(byteArrayOf(7), width = LiveCandidates.MAX_PHOTO_SIDE + 1),
            photo(byteArrayOf(7), height = LiveCandidates.MAX_PHOTO_SIDE + 1),
            LeafPhoto(byteArrayOf(7), Box(0.5f, 0.1f, 0.5f, 0.9f), 800, 600),
        )
        for (bad in refused) {
            val scan = LivePass { bad }
            assertTrue(scan.watch(0L, 500L, dense.take(1)).collected.isEmpty())
            assertTrue(scan.finish(metrics).frames.isEmpty())
        }
        val largest = photo(ByteArray(LiveCandidates.MAX_PHOTO_BYTES), LiveCandidates.MAX_PHOTO_SIDE, 1)
        assertEquals(1, LivePass { largest }.watch(0L, 500L, dense.take(1)).collected.size)
    }

    @Test
    fun aLeafThatLooksWorseTakesThePlaceOfAHealthyOne() {
        // The two sick leaves are the last ones to be looked at.
        val sick = setOf(11, 12)
        val done = pass.watch(0L, 5_000L, ordered) { if (it.id in sick) suspected else fine }
        assertTrue(done.complete)
        assertEquals(8, done.collected.size)
        assertTrue(done.collected.map { it.id }.containsAll(sick))
        val review = pass.finish(metrics)
        assertEquals(sick, review.frames.take(2).map { it.id }.toSet())
        assertEquals(8, review.frames.size)
        assertEquals(12, review.report.judgedLeaves)
        assertEquals(2, review.report.swaps)
        assertEquals(2, review.report.tracks.count { it.replaced && it.sides == 0 })
        assertEquals(8, review.report.tracks.count { it.sides == 1 })
    }

    @Test
    fun leavesThatLookAlikeDoNotTakeTurns() {
        val done = pass.watch(0L, 5_000L, ordered) { leaning(it.id * 0.02f) }
        assertEquals(600L, done.timestampMs)
        assertEquals(0, pass.finish(metrics).report.swaps)
    }

    @Test
    fun aTappedLeafKeepsItsPlaceAndGetsOneWhenAllAreTaken() {
        val scan = scan(sides = 3)
        scan.watch(0L, 400L, ordered, around(0f)) { if (it.id == 1) fine else leaning(0.2f) }
        scan.lock(1)
        // The other four turn out to be sick, and the healthiest leaf was tapped.
        val worse = scan.watch(500L, 1_000L, ordered, around(0f)) { if (it.id <= 8) fine else suspected }
        val ids = worse.collected.map { it.id }
        assertEquals(8, ids.size)
        assertTrue(ids.containsAll(listOf(1, 9, 10, 11, 12)))
        val free = (1..12).first { it !in ids }
        scan.lock(free)
        val taken = scan.watch(1_100L, 1_300L, ordered, around(0f)) { fine }
        assertEquals(8, taken.collected.size)
        assertTrue(taken.collected.map { it.id }.containsAll(listOf(1, free)))
        assertEquals(setOf(1, free), scan.finish(metrics).frames.take(2).map { it.id }.toSet())
    }

    @Test
    fun everyLeafIsPhotographedFromThreeSides() {
        val scan = scan(sides = 3)
        val leaves = dense.take(3)
        val front = scan.watch(0L, 4_500L, leaves, around(0f))
        assertFalse(front.complete)
        assertEquals(3, front.sides)
        assertTrue(front.leaves.all { it.collected && it.partial && it.sides == 1 })
        assertEquals(Hint.MOVE_ASIDE, front.hint)
        assertEquals(1, front.leaves.count { it.primary && it.hint == Hint.MOVE_ASIDE })
        // A smaller step is the same side again.
        assertTrue(scan.watch(4_600L, 5_500L, leaves, around(10f)).collected.all { it.sides == 1 })
        assertTrue(scan.watch(5_600L, 6_200L, leaves, around(16f)).collected.all { it.sides == 2 })
        val done = scan.watch(6_300L, 7_000L, leaves, around(-20f))
        assertTrue(done.complete)
        assertTrue(done.collected.all { it.sides == 3 } && done.leaves.none { it.partial })
        val review = scan.finish(metrics)
        assertEquals(listOf(3, 3, 3), review.frames.map { it.photoCount })
        // Nine different photos, and the first one of each leaf is its best.
        assertEquals(9, review.frames.flatMap { leaf -> List(3) { leaf.jpegAt(it).single() } }.distinct().size)
        assertTrue(review.frames.all { it.jpegAt(0).contentEquals(it.jpeg) })
        assertEquals(3, review.report.sidesTarget)
        assertTrue(review.report.tracks.all { it.sides == 3 })
    }

    @Test
    fun aSickLeafGetsItsNextSideBeforeAHealthyOne() {
        val scan = scan(sides = 3)
        val leaves = dense.take(6)
        scan.watch(0L, 1_000L, leaves, around(0f)) { if (it.id > 4) suspected else fine }
        val order = mutableListOf<Int>()
        scan.see(1_300L, leaves, pose = around(20f)) {
            order += it.id
            if (it.id > 4) suspected else fine
        }
        assertEquals(setOf(5, 6), order.toSet())
    }

    @Test
    fun aPersonWhoStaysOnOneSideIsNotHeldBack() {
        val scan = scan(sides = 3)
        val done = scan.watch(0L, 20_000L, dense.take(3), around(0f))
        assertTrue(done.complete)
        assertTrue(done.timestampMs in 10_000L..10_500L)
        assertEquals(listOf(1, 1, 1), scan.finish(metrics).frames.map { it.photoCount })
    }

    @Test
    fun aLeafThatStillNeedsASideIsAskedFor() {
        val scan = scan(sides = 3)
        scan.watch(0L, 1_000L, dense.take(3), around(0f))
        // The first leaf leaves the view, the others get all their sides.
        val rest = dense.take(3).drop(1)
        scan.watch(1_100L, 2_000L, rest, around(20f))
        val alone = scan.watch(2_100L, 4_500L, rest, around(40f))
        assertFalse(alone.complete)
        assertTrue(alone.leaves.none { it.partial })
        assertEquals(Hint.GO_BACK, alone.hint)
    }

    @Test
    fun theAnswerIsReadAgainstThePhotoItIsAbout() {
        val scan = scan(sides = 3)
        val one = dense.take(1)
        for ((step, degrees) in listOf(0f, 20f, 40f).withIndex()) {
            scan.watch(step * 1_000L, step * 1_000L + 900L, one, around(degrees))
        }
        val review = scan.finish(metrics)
        val leaf = review.begin().single()
        assertEquals(3, leaf.photoCount)
        val views = LiveViews(judged = 3, agree = 2, lead = 1)
        assertEquals(1, leaf.leadOf(answer.copy(views = views)))
        assertEquals(0, leaf.leadOf(answer.copy(views = views.copy(lead = 7))))
        assertEquals(0, leaf.leadOf(null))
        assertTrue(review.merge(LiveConfirmation(true, listOf(answer.copy(views = views)))))
        val track = review.report.tracks.single()
        assertEquals("pests", track.confirmedClass)
        assertEquals(views, track.serverViews)
    }

    @Test
    fun eachPhotoSaysWhichThirdOfThePlantItIsFrom() {
        val column = listOf(dense[8], dense[0], dense[4])
        pass.watch(0L, 400L, column)
        assertEquals(mapOf(1 to 2, 2 to 0, 3 to 1), pass.finish(metrics).frames.associate { it.id to it.band })
        // Side by side no leaf is higher than another.
        val row = scan().apply { watch(0L, 400L, dense.take(3)) }.finish(metrics)
        assertEquals(listOf(null, null, null), row.frames.map { it.band })
        // Seen from above the lower ones in the picture may just be nearer.
        val above = scan().apply { repeat(5) { see(it * 100L, column, upright = false) } }.finish(metrics)
        assertEquals(listOf(null, null, null), above.frames.map { it.band })
    }

    @Test
    fun theReportNamesTheTrackTemperatureOfThePass() {
        val scan = LivePass(trackTemperature = 2f) { photo(byteArrayOf(7)) }
        scan.watch(0L, 200L, dense.take(1)) { suspected.copy(probabilities = mapOf("healthy" to 0.1f, "pests" to 0.9f)) }
        val report = scan.finish(metrics).report
        assertEquals(2f, report.trackTemperature, 0f)
        assertEquals(0.75f, report.tracks.single().probabilities.getValue("pests"), 0.0001f)
        assertEquals(1f, pass.finish(metrics).report.trackTemperature, 0f)
    }

    @Test
    fun aCollectedLeafThatComesBackIsNotCollectedTwice() {
        val one = dense.take(1)
        pass.watch(0L, 200L, one)
        // Away for long enough to lose its track, while the picture stands still.
        for (time in 300L..4_000L step 100L) pass.see(time, emptyList())
        val back = pass.watch(4_100L, 4_300L, one)
        assertTrue(back.leaves.single().collected)
        assertEquals(1, back.collected.size)
        assertEquals(1, pass.finish(metrics).frames.size)
    }

    @Test
    fun aSwingToTheNextLeafDoesNotInheritTheCheckMark() {
        val one = dense.take(1)
        pass.watch(0L, 200L, one)
        // Too fast to be measured, and the next leaf is just as large and in the same place.
        pass.see(400L, emptyList(), shift = null)
        val next = pass.see(700L, one, shift = null)
        assertFalse(next.leaves.single().collected)
        assertEquals(2, pass.see(800L, one).collected.size)
        assertEquals(2, pass.finish(metrics).frames.size)
    }

    @Test
    fun oneStillCollectsManySmallLeavesAtOnce() {
        val before = pass.watch(0L, 2_000L, dense) { small }
        assertTrue(before.wantsStill)
        assertEquals(Hint.HOLD_FOR_PHOTO, before.hint)
        val after = pass.see(2_100L, dense, still = true) { suspected }
        assertEquals(8, after.collected.size)
        assertTrue(after.complete)
        assertFalse(after.wantsStill)
    }

    @Test
    fun stillsWithoutAGainAreNotAskedForForever() {
        pass.watch(0L, 1_000L, dense) { small }
        pass.see(1_100L, dense, still = true) { small }
        assertTrue(pass.watch(1_200L, 2_000L, dense) { small }.wantsStill)
        pass.see(2_100L, dense, still = true) { small }
        val frame = pass.watch(2_200L, 4_000L, dense) { small }
        assertFalse(frame.wantsStill)
        assertEquals(Hint.CLOSER, frame.hint)
    }

    @Test
    fun aLargePlantInArWantsThreeDirections() {
        fun side(sector: Int) = LeafPose(sector * 30f, 1f, cameraSector = sector)
        val pass = scan(ar = true)
        // Good looks before tracking starts must not fill all places from one side.
        assertEquals(4, scan(ar = true).watch(0L, 2_000L, dense).collected.size)
        val front = pass.watch(0L, 2_000L, dense, side(0))
        assertFalse(front.complete)
        assertEquals(4, front.collected.size)
        assertEquals(Hint.MOVE_AROUND, front.hint)
        assertFalse(front.wantsStill)
        assertEquals(6, pass.watch(2_100L, 3_500L, dense, side(1)).collected.size)
        val done = pass.watch(3_600L, 6_000L, dense, side(2))
        assertTrue(done.complete)
        assertEquals(8, done.collected.size)
    }

    @Test
    fun aPlantByAWallStillEndsInAr() {
        val done = scan(ar = true).watch(0L, 20_000L, dense, LeafPose(0f, 1f, cameraSector = 0))
        assertTrue(done.complete)
        assertEquals(8, done.collected.size)
        assertTrue(done.timestampMs < 10_000L)
    }

    @Test
    fun onlyTheAnswerForItsOwnPhotoConfirmsALeaf() {
        pass.watch(0L, 200L, dense.take(2))
        val result = pass.finish(metrics)
        val reply = LiveConfirmation(true, listOf(answer, answer.copy(abstained = true)))
        assertFalse(result.merge(reply))
        assertEquals(2, result.begin().size)
        assertTrue(result.begin().isEmpty())
        assertTrue(result.merge(reply))
        assertFalse(result.merge(reply))
        assertEquals(answer, result.answer(1))
        assertNull(result.answer(2))
        assertTrue(result.report.completed)
        assertEquals(listOf("pests", null), result.report.tracks.map { it.confirmedClass })
        assertTrue(result.report.tracks.all { it.state == LeafState.UNSURE && it.probabilities == pests })
    }

    @Test
    fun theLocalDecisionStaysInTheReportNextToTheServersAnswer() {
        pass.watch(0L, 200L, dense.take(1)) { fine }
        val result = pass.finish(metrics)
        result.begin()
        assertTrue(result.merge(LiveConfirmation(true, listOf(answer))))
        val report = result.report.tracks.single()
        assertTrue(report.audit)
        assertEquals(LeafState.SEEN, report.state)
        assertEquals(healthy, report.probabilities)
        assertEquals("pests", report.confirmedClass)
    }

    @Test
    fun lateAndPartialRepliesCannotUpdateAnyTrack() {
        val whole = LiveConfirmation(true, listOf(answer))
        val outcomes = listOf(null, LiveConfirmation(false), LiveConfirmation(true, emptyList()), LiveConfirmation(true, listOf(answer, answer)), whole)
        for (outcome in outcomes) {
            val scan = scan()
            scan.watch(0L, 200L, dense.take(1))
            val result = scan.finish(metrics)
            result.begin()
            if (outcome === whole) result.clear()
            assertFalse(result.merge(outcome))
            assertTrue(result.report.tracks.all { it.confirmedClass == null })
            assertTrue(result.begin().isEmpty())
        }
    }

    @Test
    fun theWidePhotoShowsTheMostLeavesAndCanBeClaimedOnlyOnce() {
        var wide = 0
        fun see(time: Long, leaves: List<LeafDetection>) =
            pass.observe(LeafUpdate(leaves, time, FrameShift()), { suspected }) { byteArrayOf((++wide).toByte()) }
        see(0L, dense.take(1))
        see(100L, dense.take(1))
        see(200L, dense.take(3))
        see(300L, dense.take(3))
        see(1_100L, dense.take(1))
        val result = pass.finish(metrics)
        assertTrue(result.hasOverview)
        assertArrayEquals(byteArrayOf(2), result.takePlant())
        assertNull(result.takePlant())
        assertFalse(result.hasOverview)
        assertTrue(result.begin().isNotEmpty())
    }

    @Test
    fun eachPassHasOneOperationIdSharedByBothUploads() {
        val first = pass.finish(metrics)
        val other = scan().finish(metrics)
        assertEquals(first.passId, UUID.fromString(first.passId).toString())
        assertFalse(first.passId == other.passId)
        // Claiming the uploads does not change the id they are sent under.
        val id = first.passId
        first.begin()
        first.takePlant()
        assertEquals(id, first.passId)
    }

    @Test
    fun onlyAFinishedPassIsMarkedAndClearingDropsBothUploads() {
        pass.watch(0L, 200L, dense.take(1))
        val result = pass.finish(metrics)
        assertFalse(result.report.covered)
        result.markCovered()
        assertTrue(result.report.covered)
        assertTrue(result.hasOverview)
        result.clear()
        assertFalse(result.hasOverview)
        assertNull(result.takePlant())
        assertTrue(result.begin().isEmpty())
    }

    @Test
    fun frontierAnswersConfirmAndAreMarkedInTheReport() {
        pass.watch(0L, 200L, dense.take(2))
        val result = pass.finish(metrics)
        assertEquals(2, result.begin().size)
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
