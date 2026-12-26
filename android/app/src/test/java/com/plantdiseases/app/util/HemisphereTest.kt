package com.plantdiseases.app.util

import com.google.common.truth.Truth.assertThat
import org.junit.Test

/** Pure-JVM coverage of [Hemisphere]: the decision, month mirroring and the care-plan season. */
class HemisphereTest {

    @Test
    fun latitudeWinsOverTimeZone() {
        assertThat(Hemisphere.isSouthern(-33.9, "Europe/Moscow")).isTrue()
        assertThat(Hemisphere.isSouthern(55.7, "Australia/Sydney")).isFalse()
        assertThat(Hemisphere.isSouthern(0.0, "Australia/Sydney")).isFalse()
    }

    @Test
    fun timeZoneTableDecidesWithoutLatitude() {
        listOf(
            "Australia/Perth",
            "Pacific/Auckland",
            "Africa/Johannesburg",
            "America/Sao_Paulo",
            "America/Argentina/Buenos_Aires",
            "America/Santiago",
            "America/Montevideo",
            "Antarctica/McMurdo",
        ).forEach { assertThat(Hemisphere.isSouthern(null, it)).isTrue() }
    }

    @Test
    fun unknownOrNorthernIsNorthern() {
        listOf("Europe/Moscow", "America/New_York", "Asia/Tokyo", "Mars/Base", "", null)
            .forEach { assertThat(Hemisphere.isSouthern(null, it)).isFalse() }
    }

    @Test
    fun monthMirrorsBySix() {
        assertThat(Hemisphere.mirrorMonth(1)).isEqualTo(7)
        assertThat(Hemisphere.mirrorMonth(6)).isEqualTo(12)
        assertThat(Hemisphere.mirrorMonth(7)).isEqualTo(1)
        assertThat(Hemisphere.mirrorMonth(12)).isEqualTo(6)
    }

    @Test
    fun rangeMirrorsAndWrapsTheYearEnd() {
        assertThat(Hemisphere.mirrorRange(3..9)).isEqualTo(9 to 3)
        assertThat(Hemisphere.mirrorRange(4..8)).isEqualTo(10 to 2)
        assertThat(Hemisphere.mirrorRange(10..12)).isEqualTo(4 to 6)
        assertThat(Hemisphere.mirrorRange(1..12)).isEqualTo(1 to 12)
    }

    @Test
    fun yearListRotatesBySix() {
        val rotated = Hemisphere.rotateYear((1..12).toList())
        assertThat(rotated).containsExactly(7, 8, 9, 10, 11, 12, 1, 2, 3, 4, 5, 6).inOrder()
        assertThat(Hemisphere.rotateYear(listOf(1, 2, 3))).containsExactly(1, 2, 3).inOrder()
    }

    @Test
    fun carePlanSeasonIsNullInTheNorth() {
        (1..12).forEach { assertThat(Hemisphere.carePlanSeason(false, it)).isNull() }
    }

    @Test
    fun carePlanSeasonMirrorsServerRuleInTheSouth() {
        // Server: March to October growing. Mirrored: September to April growing.
        val growing = listOf(1, 2, 3, 4, 9, 10, 11, 12)
        val dormant = listOf(5, 6, 7, 8)
        growing.forEach { assertThat(Hemisphere.carePlanSeason(true, it)).isEqualTo("growing") }
        dormant.forEach { assertThat(Hemisphere.carePlanSeason(true, it)).isEqualTo("dormant") }
    }

    @Test
    fun waterCalculatorDefaultDormant() {
        val northDormant = listOf(10, 11, 12, 1, 2)
        (1..12).forEach {
            assertThat(Hemisphere.defaultDormant(false, it)).isEqualTo(it in northDormant)
            assertThat(Hemisphere.defaultDormant(true, it)).isEqualTo(Hemisphere.mirrorMonth(it) in northDormant)
        }
        assertThat(Hemisphere.defaultDormant(true, 7)).isTrue()
    }
}
