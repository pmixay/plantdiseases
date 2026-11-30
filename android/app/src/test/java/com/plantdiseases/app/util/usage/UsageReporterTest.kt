package com.plantdiseases.app.util.usage

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.data.model.AnalysisResponse
import com.plantdiseases.app.data.model.UsageAquaDay
import com.plantdiseases.app.data.model.UsageDailyRequest
import com.plantdiseases.app.data.model.UsageDailyResponse
import com.plantdiseases.app.data.remote.UsageDailyResult
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Test
import java.time.Clock
import java.time.Instant
import java.time.ZoneOffset

class UsageReporterTest {

    private val clock = Clock.fixed(Instant.parse("2026-11-27T12:00:00Z"), ZoneOffset.UTC)
    private val storage = object : UsageStateStorage {
        private var value: String? = null

        override fun read(): String? = value

        override fun write(value: String) {
            this.value = value
        }
    }
    private val store = UsageStatsStore(storage, clock)
    private val sent = mutableListOf<UsageDailyRequest>()
    private var answer = UsageDailyResult.ACCEPTED
    private var schedules = 0
    private val reporter = UsageReporter(
        store = store,
        api = { body ->
            sent += body
            answer
        },
        environment = {
            UsageReportInputs(
                appVersion = "1.9",
                appBuild = 19,
                androidApi = 34,
                signedIn = true,
                locale = "ru",
                installTimes = InstallTimes(clock.millis(), clock.millis()),
            )
        },
        scheduler = { schedules += 1 },
    )

    @Test
    fun appStartsQueueTheReportUntilItWasAccepted() = runBlocking<Unit> {
        reporter.onAppStart()
        reporter.onAppStart()
        assertThat(schedules).isEqualTo(2)

        assertThat(reporter.sendDailyReport()).isEqualTo(UsageSendOutcome.SENT)

        reporter.onAppStart()
        assertThat(schedules).isEqualTo(2)
        assertThat(reporter.sendDailyReport()).isEqualTo(UsageSendOutcome.ALREADY_SENT)
        assertThat(sent).hasSize(1)
    }

    @Test
    fun nothingIsMarkedSentWhenDeliveryFails() = runBlocking<Unit> {
        seedYesterdayAquaScan()
        reporter.onAppStart()
        val before = store.snapshot()

        answer = UsageDailyResult.RETRY
        assertThat(reporter.sendDailyReport()).isEqualTo(UsageSendOutcome.RETRY)
        assertThat(store.snapshot()).isEqualTo(before)

        answer = UsageDailyResult.REJECTED
        assertThat(reporter.sendDailyReport()).isEqualTo(UsageSendOutcome.REJECTED)
        assertThat(store.snapshot()).isEqualTo(before)
        assertThat(store.snapshot().lastReportedDay).isNull()
        assertThat(store.snapshot().installReported).isFalse()
        assertThat(store.snapshot().aquaDays.keys).containsExactly("2026-11-26")

        answer = UsageDailyResult.ACCEPTED
        assertThat(reporter.sendDailyReport()).isEqualTo(UsageSendOutcome.SENT)
        // Every attempt carried the same pending install and Aqua day.
        assertThat(sent.map { it.install }).containsExactly(true, true, true)
        assertThat(sent.map { it.aquaDays.single().day }).containsExactly("2026-11-26", "2026-11-26", "2026-11-26")
        assertThat(store.snapshot().lastReportedDay).isEqualTo("2026-11-27")
        assertThat(store.snapshot().installReported).isTrue()
        assertThat(store.snapshot().aquaDays).isEmpty()
    }

    @Test
    fun aquaResultsAreCountedAsAbstainedOrByClass() = runBlocking<Unit> {
        val yesterday = UsageStatsStore(storage, Clock.fixed(Instant.parse("2026-11-26T09:00:00Z"), ZoneOffset.UTC))
        val yesterdayReporter = UsageReporter(yesterday, { UsageDailyResult.RETRY }, { error("unused") }, {})
        yesterdayReporter.recordAquaScan(aquaResult("leaf_spot", abstained = false))
        yesterdayReporter.recordAquaScan(aquaResult("not_a_plant", abstained = true))
        // A natural not_a_plant argmax is a rejection even without the flag.
        yesterdayReporter.recordAquaScan(aquaResult("not_a_plant", abstained = false))

        reporter.sendDailyReport()

        val day = sent.single().aquaDays.single()
        assertThat(day.scans).isEqualTo(3)
        assertThat(day.abstained).isEqualTo(2)
        assertThat(day.classes).containsExactly("leaf_spot", 1)
    }

    @Test
    fun requestBodyUsesExactlyTheContractFieldNames() {
        val body = UsageDailyRequest(
            schema = 1,
            appVersion = "1.9",
            appBuild = 19,
            androidApi = 34,
            signedIn = true,
            locale = "ru",
            firstInWeek = false,
            firstInMonth = false,
            activeDays7 = 4,
            activeDays28 = 11,
            opensPrevDay = 3,
            install = false,
            aquaDays = listOf(
                UsageAquaDay(day = "2026-11-27", scans = 2, abstained = 0, classes = mapOf("leaf_spot" to 1, "healthy" to 1)),
            ),
        )
        // The Ktor client's JSON leaves encodeDefaults off; the body has no
        // defaults, so every field is written anyway. The exact key set also
        // proves that no identifier of any kind is part of it.
        val encoded = Json.parseToJsonElement(Json.encodeToString(UsageDailyRequest.serializer(), body)).jsonObject

        assertThat(encoded.keys).containsExactly(
            "schema",
            "app_version",
            "app_build",
            "android_api",
            "signed_in",
            "locale",
            "first_in_week",
            "first_in_month",
            "active_days_7",
            "active_days_28",
            "opens_prev_day",
            "install",
            "aqua_days",
        )
        val aquaDay = encoded.getValue("aqua_days").jsonArray.single().jsonObject
        assertThat(aquaDay.keys).containsExactly("day", "scans", "abstained", "classes")
        assertThat(aquaDay.getValue("classes").jsonObject.getValue("leaf_spot").jsonPrimitive.int).isEqualTo(1)
        assertThat(encoded.getValue("active_days_28").jsonPrimitive.int).isEqualTo(11)
    }

    @Test
    fun responseDecodes() {
        val json = Json { ignoreUnknownKeys = true }

        val decoded = json.decodeFromString(UsageDailyResponse.serializer(), """{"ok":true,"recorded":false}""")

        assertThat(decoded).isEqualTo(UsageDailyResponse(ok = true, recorded = false))
    }

    @Test
    fun appStartCounterCountsProcessStartAndLongBackgroundReturnsOnly() {
        var starts = 0
        val counter = AppStartCounter { starts += 1 }
        val threshold = AppStartCounter.BACKGROUND_RESTART_MS

        counter.activityStarted(nowMs = 1_000L)
        assertThat(starts).isEqualTo(1)
        // A second activity on top, and a configuration change gap.
        counter.activityStarted(nowMs = 2_000L)
        counter.activityStopped(nowMs = 2_100L)
        counter.activityStopped(nowMs = 3_000L)
        counter.activityStarted(nowMs = 3_050L)
        assertThat(starts).isEqualTo(1)
        // A short trip to the background.
        counter.activityStopped(nowMs = 10_000L)
        counter.activityStarted(nowMs = 10_000L + threshold - 1)
        assertThat(starts).isEqualTo(1)
        // Thirty minutes away.
        counter.activityStopped(nowMs = 20_000L + threshold)
        counter.activityStarted(nowMs = 20_000L + 2 * threshold)
        assertThat(starts).isEqualTo(2)
        // Unbalanced stops never go negative or count.
        counter.activityStopped(nowMs = 30_000L + 2 * threshold)
        counter.activityStopped(nowMs = 30_001L + 2 * threshold)
        counter.activityStarted(nowMs = 30_002L + 2 * threshold)
        assertThat(starts).isEqualTo(2)
    }

    private fun seedYesterdayAquaScan() {
        UsageStatsStore(storage, Clock.fixed(Instant.parse("2026-11-26T09:00:00Z"), ZoneOffset.UTC))
            .recordAquaScan("healthy", abstained = false)
    }

    private fun aquaResult(classKey: String, abstained: Boolean) = AnalysisResponse(
        classKey = classKey,
        diseaseName = classKey,
        confidence = 0.9f,
        abstained = abstained,
    )
}
