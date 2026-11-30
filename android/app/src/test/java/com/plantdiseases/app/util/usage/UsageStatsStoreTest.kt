package com.plantdiseases.app.util.usage

import com.google.common.truth.Truth.assertThat
import org.junit.Test
import java.time.Clock
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset

/** The local rules behind the anonymous daily usage report
 *  (docs/USAGE_METRICS.md section 2), on a fixed clock and in-memory storage. */
class UsageStatsStoreTest {

    private val clock = MutableClock(Instant.parse("2026-11-27T12:00:00Z"))
    private val storage = MemoryStorage()
    private val store = UsageStatsStore(storage, clock)

    @Test
    fun firstStartOfEachUtcDayAsksForOneReport() {
        clock.at("2026-11-27T23:50:00Z")
        assertThat(store.recordAppStart()).isTrue()
        // Still due until the server accepted it.
        assertThat(store.recordAppStart()).isTrue()

        store.markReported(checkNotNull(store.prepareReport(inputs())))

        assertThat(store.recordAppStart()).isFalse()
        assertThat(store.isReportedToday()).isTrue()
        assertThat(store.prepareReport(inputs())).isNull()

        // Ten minutes later is a new UTC day.
        clock.at("2026-11-28T00:05:00Z")
        assertThat(store.isReportedToday()).isFalse()
        assertThat(store.recordAppStart()).isTrue()
        assertThat(store.snapshot().lastReportedDay).isEqualTo("2026-11-27")
    }

    @Test
    fun firstInWeekAndMonthFollowTheLastReportedIsoWeekAndMonth() {
        // Monday of ISO week 48: nothing reported yet.
        reportOn("2026-11-23").let { body ->
            assertThat(body.firstInWeek).isTrue()
            assertThat(body.firstInMonth).isTrue()
        }
        // Sunday, same week and month.
        reportOn("2026-11-29").let { body ->
            assertThat(body.firstInWeek).isFalse()
            assertThat(body.firstInMonth).isFalse()
        }
        // Monday of week 49, still November.
        reportOn("2026-11-30").let { body ->
            assertThat(body.firstInWeek).isTrue()
            assertThat(body.firstInMonth).isFalse()
        }
        // December, still week 49.
        reportOn("2026-12-01").let { body ->
            assertThat(body.firstInWeek).isFalse()
            assertThat(body.firstInMonth).isTrue()
        }
        // 2027-01-01 is still ISO week 2026-W53.
        reportOn("2026-12-31")
        reportOn("2027-01-01").let { body ->
            assertThat(body.firstInWeek).isFalse()
            assertThat(body.firstInMonth).isTrue()
        }
        assertThat(store.snapshot().lastReportedWeek).isEqualTo("2026-W53")
        assertThat(store.snapshot().lastReportedMonth).isEqualTo("2027-01")
    }

    @Test
    fun activeDaysCountDistinctUtcDaysInTheLast7And28DaysIncludingToday() {
        // Starts on 40 consecutive days, several per day.
        for (offset in 0 until 40) {
            clock.at(day("2026-10-01", offset) + "T08:00:00Z")
            store.recordAppStart()
            store.recordAppStart()
        }
        val today = day("2026-10-01", 39)
        clock.at(today + "T09:00:00Z")

        val body = checkNotNull(store.prepareReport(inputs())).body

        assertThat(body.activeDays7).isEqualTo(7)
        assertThat(body.activeDays28).isEqualTo(28)
        assertThat(store.snapshot().activeDays).hasSize(UsageLedger.ACTIVE_DAYS_KEPT)
        assertThat(store.snapshot().activeDays.last()).isEqualTo(today)
    }

    @Test
    fun activeDaysWithGapsAndTodayAlwaysCounted() {
        // Recorded in time order, as a real clock would.
        startOn("2026-10-31") // 28 days before today: outside the 28-day window
        startOn("2026-11-01") // 27 days before: inside
        startOn("2026-11-20") // 8 days before: outside the 7-day window
        startOn("2026-11-22") // 6 days before: inside
        startOn("2026-11-25")
        // A delivery on a day without a recorded start still counts today.
        clock.at("2026-11-28T10:00:00Z")

        val body = checkNotNull(store.prepareReport(inputs())).body

        assertThat(body.activeDays7).isEqualTo(3)
        assertThat(body.activeDays28).isEqualTo(5)
    }

    @Test
    fun opensPrevDayIsTheMostRecentEarlierActiveDayCapped() {
        clock.at("2026-11-20T10:00:00Z")
        repeat(60) { store.recordAppStart() }
        clock.at("2026-11-24T10:00:00Z")
        repeat(3) { store.recordAppStart() }
        // No start on the 25th or 26th.
        clock.at("2026-11-27T10:00:00Z")
        repeat(5) { store.recordAppStart() }

        assertThat(checkNotNull(store.prepareReport(inputs())).body.opensPrevDay).isEqualTo(3)

        // Seen from the 22nd, the previous active day is the 20th (60 starts).
        clock.at("2026-11-22T10:00:00Z")
        assertThat(checkNotNull(store.prepareReport(inputs())).body.opensPrevDay)
            .isEqualTo(UsageLedger.OPENS_CAP)
    }

    @Test
    fun opensPrevDayIsZeroWithoutAnEarlierActiveDay() {
        repeat(4) { store.recordAppStart() }

        assertThat(checkNotNull(store.prepareReport(inputs())).body.opensPrevDay).isEqualTo(0)
    }

    @Test
    fun installIsReportedOnceForAFreshInstall() {
        val now = clock.millis()
        val neverUpdated = InstallTimes(now - 30 * DAY_MS, now - 30 * DAY_MS)
        store.recordAppStart()

        val first = checkNotNull(store.prepareReport(inputs(neverUpdated)))
        assertThat(first.body.install).isTrue()
        store.markReported(first)
        assertThat(store.snapshot().installReported).isTrue()

        clock.at("2026-11-28T12:00:00Z")
        assertThat(checkNotNull(store.prepareReport(inputs(neverUpdated))).body.install).isFalse()
    }

    @Test
    fun installStaysPendingUntilAReportIsAccepted() {
        val now = clock.millis()
        val fresh = InstallTimes(now - DAY_MS, now - DAY_MS)

        // Prepared but never accepted: the flag stays clear for the retry.
        assertThat(checkNotNull(store.prepareReport(inputs(fresh))).body.install).isTrue()
        assertThat(store.snapshot().installReported).isFalse()
        assertThat(checkNotNull(store.prepareReport(inputs(fresh))).body.install).isTrue()
    }

    @Test
    fun installRuleCountsRecentInstallsButNeverUpdatesOfOldOnes() {
        val now = clock.millis()
        // Updated, but first installed two days ago: still a fresh install.
        assertThat(UsageLedger.isFreshInstall(InstallTimes(now - 2 * DAY_MS, now - DAY_MS), now)).isTrue()
        // Never updated: fresh however old (the first report of this install).
        assertThat(UsageLedger.isFreshInstall(InstallTimes(now - 90 * DAY_MS, now - 90 * DAY_MS), now)).isTrue()
        // An update of an install from a month ago.
        assertThat(UsageLedger.isFreshInstall(InstallTimes(now - 30 * DAY_MS, now - DAY_MS), now)).isFalse()
        // Exactly seven days old and updated since.
        assertThat(UsageLedger.isFreshInstall(InstallTimes(now - 7 * DAY_MS, now - DAY_MS), now)).isFalse()

        val updated = InstallTimes(now - 30 * DAY_MS, now - DAY_MS)
        assertThat(checkNotNull(store.prepareReport(inputs(updated))).body.install).isFalse()
        assertThat(checkNotNull(store.prepareReport(inputs(installTimes = null))).body.install).isFalse()
    }

    @Test
    fun aquaScansAggregatePerCompletedDayAndTodayIsNeverSent() {
        clock.at("2026-11-26T09:00:00Z")
        store.recordAquaScan("leaf_spot", abstained = false)
        store.recordAquaScan("leaf_spot", abstained = false)
        store.recordAquaScan("healthy", abstained = false)
        store.recordAquaScan("not_a_plant", abstained = true)
        store.recordAquaScan("unknown", abstained = true)
        // A diagnosed result without a usable class id counts as abstained.
        store.recordAquaScan("Not A Class!", abstained = false)
        clock.at("2026-11-27T09:00:00Z")
        store.recordAquaScan("pests", abstained = false)

        val report = checkNotNull(store.prepareReport(inputs()))

        assertThat(report.body.aquaDays).hasSize(1)
        val day = report.body.aquaDays.single()
        assertThat(day.day).isEqualTo("2026-11-26")
        assertThat(day.scans).isEqualTo(6)
        assertThat(day.abstained).isEqualTo(3)
        assertThat(day.classes).containsExactly("leaf_spot", 2, "healthy", 1)

        store.markReported(report)

        // The sent day is gone, today's scan waits for tomorrow's report.
        assertThat(store.snapshot().aquaDays.keys).containsExactly("2026-11-27")
        clock.at("2026-11-28T09:00:00Z")
        val next = checkNotNull(store.prepareReport(inputs()))
        assertThat(next.body.aquaDays.map { it.day }).containsExactly("2026-11-27")
        assertThat(next.body.aquaDays.single().classes).containsExactly("pests", 1)
    }

    @Test
    fun aquaKeepsAtMostSevenUnreportedDays() {
        for (offset in 0 until 12) {
            clock.at(day("2026-11-10", offset) + "T09:00:00Z")
            store.recordAquaScan("healthy", abstained = false)
        }
        clock.at("2026-11-22T09:00:00Z")

        val report = checkNotNull(store.prepareReport(inputs()))

        assertThat(report.body.aquaDays.map { it.day }).containsExactly(
            "2026-11-15",
            "2026-11-16",
            "2026-11-17",
            "2026-11-18",
            "2026-11-19",
            "2026-11-20",
            "2026-11-21",
        ).inOrder()
        assertThat(store.snapshot().aquaDays.size).isAtMost(UsageLedger.AQUA_DAYS_MAX + 1)
    }

    @Test
    fun aquaCountsStopAtTheServerBound() {
        clock.at("2026-11-26T09:00:00Z")
        repeat(UsageLedger.AQUA_COUNT_CAP + 20) { store.recordAquaScan("healthy", abstained = false) }
        clock.at("2026-11-27T09:00:00Z")

        val day = checkNotNull(store.prepareReport(inputs())).body.aquaDays.single()

        assertThat(day.scans).isEqualTo(UsageLedger.AQUA_COUNT_CAP)
        assertThat(day.classes).containsExactly("healthy", UsageLedger.AQUA_COUNT_CAP)
    }

    @Test
    fun preparingAReportMarksNothing() {
        clock.at("2026-11-26T09:00:00Z")
        store.recordAquaScan("healthy", abstained = false)
        clock.at("2026-11-27T09:00:00Z")
        store.recordAppStart()
        val before = store.snapshot()

        store.prepareReport(inputs(InstallTimes(clock.millis(), clock.millis())))

        assertThat(store.snapshot()).isEqualTo(before)
        assertThat(before.lastReportedDay).isNull()
        assertThat(before.installReported).isFalse()
    }

    @Test
    fun unreadableStoredStateStartsOver() {
        storage.write("{not json")

        assertThat(store.recordAppStart()).isTrue()
        assertThat(store.snapshot().activeDays).containsExactly("2026-11-27")
    }

    @Test
    fun localeBucketsAreEnRuOrOther() {
        assertThat(UsageLedger.localeBucket("en")).isEqualTo("en")
        assertThat(UsageLedger.localeBucket("RU")).isEqualTo("ru")
        assertThat(UsageLedger.localeBucket("de")).isEqualTo("other")
        assertThat(UsageLedger.localeBucket(null)).isEqualTo("other")
    }

    private fun reportOn(date: String) = run {
        clock.at(date + "T12:00:00Z")
        store.recordAppStart()
        val report = checkNotNull(store.prepareReport(inputs()))
        store.markReported(report)
        report.body
    }

    private fun startOn(date: String) {
        clock.at(date + "T12:00:00Z")
        store.recordAppStart()
    }

    private fun day(start: String, plusDays: Int): String =
        LocalDate.parse(start).plusDays(plusDays.toLong()).toString()

    private fun inputs(installTimes: InstallTimes? = null) = UsageReportInputs(
        appVersion = "1.9",
        appBuild = 19,
        androidApi = 34,
        signedIn = false,
        locale = "en",
        installTimes = installTimes,
    )

    private class MutableClock(private var now: Instant) : Clock() {
        fun at(instant: String) {
            now = Instant.parse(instant)
        }

        override fun getZone(): ZoneId = ZoneOffset.UTC

        override fun withZone(zone: ZoneId): Clock = this

        override fun instant(): Instant = now
    }

    private class MemoryStorage : UsageStateStorage {
        private var value: String? = null

        override fun read(): String? = value

        override fun write(value: String) {
            this.value = value
        }
    }

    private companion object {
        const val DAY_MS = 24L * 60 * 60 * 1000
    }
}
