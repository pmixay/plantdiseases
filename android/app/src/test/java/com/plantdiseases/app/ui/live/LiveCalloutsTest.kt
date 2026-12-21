package com.plantdiseases.app.ui.live

import android.app.Application
import android.graphics.RectF
import androidx.test.core.app.ApplicationProvider
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Box
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LeafDetection
import com.plantdiseases.app.util.live.LeafObservation
import com.plantdiseases.app.util.live.LeafState
import com.plantdiseases.app.util.live.LivePass
import com.plantdiseases.app.util.live.Quality
import com.plantdiseases.app.util.live.VisibleLeaf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveCalloutsTest {
    private val selector = LiveCallouts()
    private val box = Box(0f, 0f, 0.4f, 0.4f)
    private val primary = VisibleLeaf(1, box, LeafState.SCANNING, checking = true, hint = Hint.CLOSER, primary = true)
    private val second = VisibleLeaf(2, box, LeafState.SEEN, checking = true)
    private val flag = VisibleLeaf(3, box, LeafState.UNSURE)
    private val sample = VisibleLeaf(4, box, LeafState.HEALTHY, sampled = true)

    @Test
    fun lockImmediatelyReplacesAHeldCalloutAndSurvivesTheOutlineCap() {
        selector.select(listOf(primary, flag), true, 0)
        val crowd = (10..28).map { flag.copy(id = it) }
        val chosen = second.copy(locked = true, captured = true)
        val leaves = listOf(primary, flag) + crowd + chosen
        val labels = selector.select(leaves, true, 100)
        assertEquals(2, labels.size)
        assertEquals(chosen, labels.first().leaf)
        assertEquals(CameraLabel.CAPTURED, labels.first().label)
        assertEquals(chosen, sampleOutlines(leaves, labels).first())
        assertEquals(8, sampleOutlines(leaves, labels).size)
        assertEquals(CameraLabel.FIT, leafLabel(primary.copy(locked = true, hint = Hint.FIT_LEAF)))
    }

    @Test
    fun primaryAndFlagWinEvenInACrowdAndHaveOutlines() {
        val others = (5..60).map { flag.copy(id = it) }
        val leaves = listOf(sample, second, flag) + others + primary
        val chosen = selector.select(leaves, true, 0)
        assertEquals(listOf(1, 3), chosen.map { it.leaf.id })
        assertEquals(listOf(CameraLabel.CLOSER, CameraLabel.CHECK), chosen.map { it.label })
        val outlines = sampleOutlines(leaves, chosen)
        assertEquals(8, outlines.size)
        assertTrue(outlines.containsAll(listOf(primary, flag)))
    }

    @Test
    fun completedFlagsAreCheckedOnlyWhenTheyCountForThePlan() {
        val finished = flag.copy(finished = true)
        val idle = VisibleLeaf(5, box, LeafState.SCANNING)
        val leaves = listOf(idle, finished, sample)
        assertEquals(sample, selector.select(leaves, true, 0).single().leaf)
        assertEquals(listOf(3, 4), selector.select(leaves, false, 2_000).map { it.leaf.id })
        assertEquals(CameraLabel.CHECKED, leafLabel(finished))
        assertEquals(CameraLabel.CHECKED, leafLabel(sample))
        assertTrue(selector.select(listOf(idle), true, 2_100).isEmpty())
    }

    @Test
    fun holdsIdsAndTextButFollowsTheLatestBoxAndDropsLostTracks() {
        selector.select(listOf(primary, second), false, 100)
        val moved = primary.copy(box = Box(0.1f, 0.1f, 0.5f, 0.5f), hint = Hint.MORE_LIGHT)
        val next = listOf(flag, second, moved)
        val held = selector.select(next, false, 1_299)
        assertEquals(listOf(moved, second), held.map { it.leaf })
        assertEquals(CameraLabel.CLOSER, held.first().label)
        val changed = selector.select(next, false, 1_300)
        assertEquals(listOf(CameraLabel.DARK, CameraLabel.CHECK), changed.map { it.label })
        assertEquals(second, selector.select(listOf(second), false, 1_301).single().leaf)
    }

    @Test
    fun qualityComesBeforeQuestionsAndFinishedLeavesStopAsking() {
        assertEquals(CameraLabel.STILL, leafLabel(flag.copy(hint = Hint.HOLD_STILL)))
        assertEquals(CameraLabel.GLARE, leafLabel(flag.copy(hint = Hint.REDUCE_GLARE)))
        assertEquals(CameraLabel.TURN, leafLabel(flag.copy(hint = Hint.SHOW_UNDERSIDE)))
        assertEquals(CameraLabel.CHECK, leafLabel(flag.copy(state = LeafState.DISEASED)))
        assertEquals(CameraLabel.ANGLE, leafLabel(second))
        selector.select(listOf(primary), false, 0)
        val done = primary.copy(finished = true)
        assertEquals(CameraLabel.CHECKED, selector.select(listOf(done), false, 100).single().label)
    }

    @Test
    fun passKeepsTheTwoCropProblemsSeparate() {
        val detections = listOf(LeafDetection(box, 1f), LeafDetection(Box(0.5f, 0f, 1f, 1f), 1f))
        val frame = LivePass().observe(detections, 100, { track ->
            LeafObservation(Quality(200, 200.0, if (track.box == box) 1f else 0f))
        }) { null }
        val chosen = selector.select(frame.leaves, false, 100)
        assertEquals(Hint.MORE_LIGHT, frame.hint)
        assertEquals(listOf(CameraLabel.DARK, CameraLabel.GLARE), chosen.map { it.label })
        assertEquals(box, chosen.last().leaf.box)
    }

    @Test
    fun planChoosesScreenEdgeAndDoesNotGuessForAnOrdinaryFrame() {
        assertEquals(CameraLabel.UPPER, edgeLabel(Hint.SHOW_UPPER, null))
        assertEquals(CameraLabel.MIDDLE, edgeLabel(Hint.SHOW_MIDDLE, null))
        assertEquals(CameraLabel.LOWER, edgeLabel(Hint.SHOW_LOWER, null))
        assertEquals(CameraLabel.LOWER, edgeLabel(Hint.SHOW_OLDER_LEAVES, null))
        assertEquals(CameraLabel.NEWEST, edgeLabel(Hint.SHOW_NEWEST_LEAVES, null))
        assertEquals(CameraLabel.LEFT, edgeLabel(Hint.SHOW_LEFT, null))
        assertEquals(CameraLabel.RIGHT, edgeLabel(Hint.SHOW_RIGHT, null))
        assertEquals(CameraLabel.MORE, edgeLabel(Hint.SHOW_MORE, null))
        assertEquals(CameraLabel.AROUND, edgeLabel(Hint.MOVE_AROUND, null))
        assertNull(edgeLabel(Hint.KEEP_GOING, null))
        assertNull(edgeLabel(Hint.FIND_LEAVES, null))
    }

    @Test
    fun ringFollowsTheGuideUntilSufficientUnlessSamplingStillRequiresMovement() {
        val ar = ArProgress(ArDirection.LEFT, setOf(0), 24, 0, 1)
        assertEquals(CameraLabel.MOVE_LEFT, edgeLabel(Hint.KEEP_GOING, ar))
        assertEquals(CameraLabel.MOVE_RIGHT, edgeLabel(Hint.MOVE_AROUND, ar.copy(direction = ArDirection.RIGHT)))
        assertEquals(CameraLabel.HIGHER, edgeLabel(null, ar.copy(direction = ArDirection.HIGHER)))
        assertEquals(CameraLabel.LOWER_CAMERA, edgeLabel(null, ar.copy(direction = ArDirection.LOWER)))
        assertNull(edgeLabel(null, ar.copy(direction = ArDirection.TRACKING)))
        assertNull(edgeLabel(null, ar.copy(direction = ArDirection.AIM)))
        val sufficient = ar.copy(covered = (0..16).toSet())
        assertNull(edgeLabel(Hint.KEEP_GOING, sufficient))
        assertEquals(CameraLabel.MOVE_LEFT, edgeLabel(Hint.MOVE_AROUND, sufficient))
    }

    @Test
    fun sharedBoxesStayInsideTheLetterboxedCameraAndClearOfEachOtherAndControls() {
        val resources = ApplicationProvider.getApplicationContext<Application>().resources
        val dp = resources.displayMetrics.density
        val pills = CameraPills(resources)
        val viewport = RectF(60 * dp, 100 * dp, 420 * dp, 660 * dp)
        val leaf = RectF(60 * dp, 100 * dp, 120 * dp, 300 * dp)
        pills.begin(viewport, 0, (500 * dp).toInt(), null)
        val edge = checkNotNull(pills.placeEdge(CameraLabel.LOWER))
        val first = checkNotNull(pills.placeLeaf(CameraLabel.STILL, leaf))
        val other = checkNotNull(pills.placeLeaf(CameraLabel.TURN, leaf))
        assertTrue(first.left >= viewport.left && first.top >= viewport.top)
        assertTrue(first.bottom < other.top && other.bottom < edge.top)
        assertTrue(other.right <= viewport.right && edge.bottom <= 500 * dp)
        val ring = RectF(first.left, first.top, first.right, first.bottom)
        pills.begin(viewport, 0, (500 * dp).toInt(), ring)
        assertTrue(checkNotNull(pills.placeLeaf(CameraLabel.STILL, leaf)).top > ring.bottom)
        pills.begin(viewport, 0, 1, null)
        assertNull(pills.placeEdge(CameraLabel.UPPER))
    }
}
