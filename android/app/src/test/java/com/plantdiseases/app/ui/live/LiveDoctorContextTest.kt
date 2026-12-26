package com.plantdiseases.app.ui.live

import android.app.Application
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.util.live.LiveResultData
import com.plantdiseases.app.util.live.LiveSpecies
import com.plantdiseases.app.util.live.liveAnswer
import com.plantdiseases.app.util.live.liveScanLeaf
import com.plantdiseases.app.util.live.resultBox
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class LiveDoctorContextTest {
    /** `_DIAG_TOKEN_RE` and the cap in the server's `plant_doctor.py`: anything else never reaches the doctor. */
    private val serverToken = Regex("^[a-z][a-z0-9_]{0,40}(:[a-z0-9_]{1,40})?$")
    private val serverLimit = 8
    private val species = LiveSpecies("Ficus elastica", "Rubber plant")

    /** Three lower leaves with leaf spot, a healthy upper one and one without an answer. */
    private fun data(sure: Boolean = true): LiveResultData {
        val spots = liveAnswer("leaf_spot", if (sure) 0.9f else 0.6f)
        val leaves = (1..3).map { liveScanLeaf(it, resultBox, spots, sure, band = 2) } +
            liveScanLeaf(4, resultBox, liveAnswer("healthy"), true, band = 0) +
            liveScanLeaf(5, resultBox, null, false)
        return LiveResultData(leaves, leaves.map { { null } })
    }

    private fun warnings(context: LiveDoctorContext?) =
        (context?.diagnosis(null)?.get("warnings") as List<*>).map { it.toString() }

    @Test
    fun theDoctorLearnsTheFindingAndHowManyLeavesHaveIt() {
        val context = LiveDoctorContext.of("pass", "Rubber plant", data(), species)
        val finding = requireNotNull(context).diagnosis(null)
        assertThat(finding["class_name"]).isEqualTo("leaf_spot")
        assertThat(finding["species"]).isEqualTo("Ficus elastica")
        assertThat(warnings(context)).containsExactly(
            "live_scan_of_several_leaves",
            "leaves_with_this_finding:3_of_5",
            "leaves_not_judged:1",
            "damage_mostly_on:lower_leaves",
        )
        val doubted = warnings(LiveDoctorContext.of("pass", "Rubber plant", data(sure = false), species))
        assertThat(doubted).contains("finding_not_certain")
    }

    @Test
    fun everyFactHasAShapeThatTheServerPassesOn() {
        for (sure in listOf(true, false)) {
            val tokens = warnings(LiveDoctorContext.of("pass", "Rubber plant", data(sure), species))
            assertThat(tokens.size).isAtMost(serverLimit)
            assertThat(tokens.filterNot(serverToken::matches)).isEmpty()
        }
    }

    @Test
    fun aRestoredSheetTalksAboutTheSameScanAndAGardenPlantAddsItsOwnName() {
        val context = requireNotNull(LiveDoctorContext.of("pass", "Rubber plant", data(), species))
        val restored = requireNotNull(LiveDoctorContext.from(context.toBundle()))
        assertThat(restored.passId).isEqualTo("pass")
        assertThat(restored.title).isEqualTo("Rubber plant")
        assertThat(restored.diagnosis(null)).isEqualTo(context.diagnosis(null))
        assertThat(LiveDoctorContext.from(null)).isNull()

        val plant = PlantEntity(id = 7, name = "Fred", scientificName = "Ficus lyrata")
        val about = restored.diagnosis(plant)
        assertThat(about["plant_name"]).isEqualTo("Fred")
        assertThat(about["species"]).isEqualTo("Ficus lyrata")
        assertThat(about["class_name"]).isEqualTo("leaf_spot")
    }

    @Test
    fun withoutAVerdictThereIsNothingToAskAbout() {
        val unclear = LiveResultData(listOf(liveScanLeaf(1, resultBox, null, false)), List(1) { { null } })
        assertThat(LiveDoctorContext.of("pass", "Plant", unclear, null)).isNull()
    }
}
