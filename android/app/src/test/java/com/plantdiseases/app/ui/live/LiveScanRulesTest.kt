package com.plantdiseases.app.ui.live

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.ArDirection
import com.plantdiseases.app.util.live.ArProgress
import com.plantdiseases.app.util.live.Hint
import com.plantdiseases.app.util.live.LiveFrame
import com.plantdiseases.app.util.live.LiveTuning
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScanRulesTest {
    private fun shot(hint: Hint, light: Hint? = null, walk: ArDirection? = null, angles: Int? = null) = LiveShot(
        LiveFrame(emptyList(), hint, 3, 0, angles = angles),
        light,
        480,
        640,
        walk = walk?.let { ArProgress(it, emptySet(), 24, 0, 1) },
    )

    @Test
    fun anAdviceStaysLongEnoughToBeReadUnlessTheNewOneIsAboutLight() {
        val line = HintLine()
        assertThat(line.next(0, shot(Hint.CLOSER))).isEqualTo(R.string.live_scan_closer)
        assertThat(line.next(LiveTuning.HINT_MS - 1, shot(Hint.HOLD_STILL))).isEqualTo(R.string.live_scan_closer)
        assertThat(line.next(LiveTuning.HINT_MS, shot(Hint.HOLD_STILL))).isEqualTo(R.string.live_scan_still)
        assertThat(line.next(LiveTuning.HINT_MS + 1, shot(Hint.CLOSER, light = Hint.MORE_LIGHT)))
            .isEqualTo(R.string.live_scan_dark)
    }

    @Test
    fun theWalkSpeaksOnlyWhenTheLeavesNeedNothing() {
        fun first(shot: LiveShot) = HintLine().next(0, shot)
        assertThat(first(shot(Hint.KEEP_GOING, walk = ArDirection.LEFT, angles = 1))).isEqualTo(R.string.live_scan_left)
        assertThat(first(shot(Hint.MOVE_AROUND, walk = ArDirection.HIGHER, angles = 1)))
            .isEqualTo(R.string.live_scan_higher)
        assertThat(first(shot(Hint.CLOSER, walk = ArDirection.LEFT, angles = 1))).isEqualTo(R.string.live_scan_closer)
        assertThat(first(shot(Hint.KEEP_GOING, walk = ArDirection.LEFT, angles = LiveTuning.AR_MIN_ANGLES)))
            .isEqualTo(R.string.live_scan_continue)
        assertThat(first(shot(Hint.KEEP_GOING, walk = ArDirection.COVERED, angles = 1)))
            .isEqualTo(R.string.live_scan_continue)
    }

    @Test
    fun beforeThePlantHasItsPlaceTheWalkSaysWhatToDo() {
        val looking = ArProgress(ArDirection.FIND, emptySet(), 24, null, null)
        assertThat(HintLine().next(0, LiveShot(null, null, 480, 640, walk = looking)))
            .isEqualTo(R.string.live_scan_find)
        assertThat(HintLine().next(0, LiveShot(null, null, 480, 640))).isEqualTo(R.string.live_scan_ready)
    }

    @Test
    fun theTorchIsOfferedAfterASecondOfDarknessAndStays() {
        val torch = TorchOffer()
        assertThat(torch.update(0, dark = true)).isFalse()
        assertThat(torch.update(900, dark = false)).isFalse()
        assertThat(torch.update(1_000, dark = true)).isFalse()
        assertThat(torch.update(1_999, dark = true)).isFalse()
        assertThat(torch.update(2_000, dark = true)).isTrue()
        // Its own light must not take the button away.
        assertThat(torch.update(9_000, dark = false)).isTrue()
    }

    @Test
    fun aPassOutlivesAPauseOfUpToAMinute() {
        val pause = PauseLimit()
        assertThat(pause.resumed(0)).isTrue()
        pause.paused(1_000)
        assertThat(pause.resumed(60_999)).isTrue()
        assertThat(pause.resumed(900_000)).isTrue()
        pause.paused(1_000)
        assertThat(pause.resumed(61_000)).isFalse()
    }

    @Test
    fun theFirstRunSheetComesOnceAndThePhotoNoteThreeTimes() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val intro = LiveIntro(context)
        assertThat(intro.seen).isFalse()
        intro.seen = true
        assertThat(LiveIntro(context).seen).isTrue()
        repeat(3) {
            assertThat(intro.showsPrivacy).isTrue()
            intro.scanned()
        }
        assertThat(LiveIntro(context).showsPrivacy).isFalse()
    }
}
