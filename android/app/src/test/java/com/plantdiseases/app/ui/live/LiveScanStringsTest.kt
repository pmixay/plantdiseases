package com.plantdiseases.app.ui.live

import android.app.Application
import android.content.Context
import android.content.res.Configuration
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import com.plantdiseases.app.R
import com.plantdiseases.app.util.live.Hint
import java.util.Locale
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveScanStringsTest {
    private val english = speaking("en")
    private val russian = speaking("ru")

    private fun speaking(language: String): Context {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val configuration = Configuration(context.resources.configuration).apply { setLocale(Locale.forLanguageTag(language)) }
        return context.createConfigurationContext(configuration)
    }

    @Test
    fun sensitivityDisclosureStatesAllUnsupportedClaims() {
        val text = english.getString(R.string.live_scan_map_note)
        assertThat(text).contains("location")
        assertThat(text).contains("size")
        assertThat(text).contains("severity")
    }

    @Test
    fun everySituationHasATextInBothLanguagesAndAWayOn() {
        for (step in LiveStep.entries) {
            val texts = listOf(english.getString(step.text), russian.getString(step.text))
            assertWithMessage(step.name).that(texts[0]).isNotEmpty()
            assertWithMessage(step.name).that(texts[1]).isNotEqualTo(texts[0])
        }
        // The steps without a button. A pass ends by itself, and the others wait for one answer each.
        assertThat(LiveStep.entries.filter { it.way == null })
            .containsExactly(LiveStep.PREPARING, LiveStep.DOWNLOADING, LiveStep.SCANNING, LiveStep.FINISHING)
        assertThat(LiveStep.entries.filter { it.busy })
            .containsExactly(LiveStep.PREPARING, LiveStep.DOWNLOADING, LiveStep.FINISHING)
    }

    @Test
    fun theDisplayStaysOnOnlyWhileTheUserHasNothingToTap() {
        for (step in LiveStep.entries) assertWithMessage(step.name).that(step.awake).isEqualTo(step.way == null)
        assertThat(LiveStep.SCANNING.awake).isTrue()
    }

    @Test
    fun aReturnToTheScreenRetriesWhatCouldHaveChangedOutsideTheApp() {
        assertThat(LiveStep.entries.filter { it.retriesOnReturn }).containsExactly(
            LiveStep.NO_PERMISSION,
            LiveStep.PERMISSION_BLOCKED,
            LiveStep.CAMERA_FAILED,
            LiveStep.OFFLINE,
            LiveStep.NO_SERVER,
        )
    }

    @Test
    fun everyHintHasItsOwnShortLine() {
        for (context in listOf(english, russian)) {
            val lines = Hint.entries.map { context.getString(hintText(it)) }
            assertThat(lines).containsNoDuplicates()
            for (line in lines) assertWithMessage(line).that(line.length).isIn(1..60)
        }
    }

    @Test
    fun nothingCallsTheScanATest() {
        val names = R.string::class.java.fields.filter { it.name.startsWith("live_") }
        assertThat(names).isNotEmpty()
        for (name in names) {
            val id = name.getInt(null)
            assertWithMessage(name.name).that(english.getString(id)).doesNotContainMatch("(?i)\\btest")
            assertWithMessage(name.name).that(russian.getString(id)).doesNotContainMatch("(?iu)тест")
        }
    }

    @Test
    fun flaggedLeavesAgreeWithTheirNumber() {
        fun Context.flagged(count: Int) = resources.getQuantityString(R.plurals.live_scan_flagged, count, count)
        assertThat(english.flagged(1)).isEqualTo("1 leaf needs a closer look")
        assertThat(english.flagged(2)).isEqualTo("2 leaves need a closer look")
        assertThat(russian.flagged(1)).isEqualTo("1 лист нужно рассмотреть ближе")
        assertThat(russian.flagged(2)).isEqualTo("2 листа нужно рассмотреть ближе")
        assertThat(russian.flagged(5)).isEqualTo("5 листьев нужно рассмотреть ближе")
    }
}
