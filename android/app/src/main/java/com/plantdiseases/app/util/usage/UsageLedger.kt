package com.plantdiseases.app.util.usage

import com.plantdiseases.app.data.model.UsageAquaDay
import com.plantdiseases.app.data.model.UsageDailyRequest
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.LocalDate
import java.time.YearMonth
import java.time.temporal.IsoFields

/** On-device (Aqua) scans of one UTC day, kept until that day is reported. */
@Serializable
data class AquaDayCounts(
    @SerialName("scans") val scans: Int = 0,
    @SerialName("abstained") val abstained: Int = 0,
    @SerialName("classes") val classes: Map<String, Int> = emptyMap(),
)

/**
 * Everything the daily usage report is derived from, stored locally only.
 * Dates are UTC `yyyy-MM-dd`, the week is ISO `yyyy-Www`, the month `yyyy-MM`.
 * It holds counts and dates, never an identifier.
 */
@Serializable
data class UsageState(
    @SerialName("last_reported_day") val lastReportedDay: String? = null,
    @SerialName("last_reported_week") val lastReportedWeek: String? = null,
    @SerialName("last_reported_month") val lastReportedMonth: String? = null,
    /** UTC days with at least one app start, oldest first, at most 28. */
    @SerialName("active_days") val activeDays: List<String> = emptyList(),
    /** App starts per active day (only days still in [activeDays]). */
    @SerialName("opens") val opensByDay: Map<String, Int> = emptyMap(),
    @SerialName("install_reported") val installReported: Boolean = false,
    /** Aqua scans per UTC day: today plus at most 7 unreported earlier days. */
    @SerialName("aqua_days") val aquaDays: Map<String, AquaDayCounts> = emptyMap(),
)

/** Package install times from PackageManager, in epoch milliseconds. */
data class InstallTimes(val firstInstallMillis: Long, val lastUpdateMillis: Long)

/** The non-stored dimensions of a report, read from the app at send time. */
data class UsageReportInputs(
    val appVersion: String,
    val appBuild: Int,
    val androidApi: Int,
    val signedIn: Boolean,
    /** `en`, `ru` or `other` (see [UsageLedger.localeBucket]). */
    val locale: String,
    /** Null when the package info could not be read: then never `install`. */
    val installTimes: InstallTimes?,
)

/** A report built from the state, plus what to mark once the server took it. */
data class PreparedReport(
    val day: LocalDate,
    val body: UsageDailyRequest,
    val aquaDayKeys: Set<String>,
)

/**
 * The pure rules of the anonymous daily usage report
 * (docs/USAGE_METRICS.md section 2). Every function takes the state and the
 * current UTC date and returns a new state or a report; storage and the clock
 * live in [UsageStatsStore].
 */
object UsageLedger {
    const val SCHEMA = 1
    const val ACTIVE_DAYS_KEPT = 28
    const val WEEK_DAYS = 7
    const val AQUA_DAYS_MAX = 7
    const val OPENS_CAP = 50
    const val AQUA_COUNT_CAP = 500
    const val FRESH_INSTALL_WINDOW_MS = 7L * 24 * 60 * 60 * 1000

    private const val LOCALE_EN = "en"
    private const val LOCALE_RU = "ru"
    private const val LOCALE_OTHER = "other"
    private const val WEEK_DIGITS = 2

    // Class ids are short snake_case keys (leaf_spot, healthy, ...). Anything
    // else would make the server reject the whole report, so such a scan is
    // counted without a class.
    private val classKeyPattern = Regex("^[a-z][a-z0-9_]{0,63}$")

    /** Count one app start today: today becomes an active day and its open
     *  count goes up (capped at [OPENS_CAP]). */
    fun recordStart(state: UsageState, today: LocalDate): UsageState {
        val pruned = prune(state, today)
        val key = today.toString()
        val days = if (key in pruned.activeDays) pruned.activeDays else pruned.activeDays + key
        val opens = ((pruned.opensByDay[key] ?: 0) + 1).coerceAtMost(OPENS_CAP)
        return pruned.copy(activeDays = days, opensByDay = pruned.opensByDay + (key to opens))
    }

    /** True while today has not been reported yet. */
    fun needsReport(state: UsageState, today: LocalDate): Boolean = state.lastReportedDay != today.toString()

    /** Count one on-device scan today: abstained, or diagnosed as [classKey]. */
    fun recordAquaScan(
        state: UsageState,
        today: LocalDate,
        classKey: String?,
        abstained: Boolean,
    ): UsageState {
        val pruned = prune(state, today)
        val key = today.toString()
        val current = pruned.aquaDays[key] ?: AquaDayCounts()
        if (current.scans >= AQUA_COUNT_CAP) return pruned
        val diagnosedClass = classKey?.trim()?.takeIf { !abstained && classKeyPattern.matches(it) }
        val next = if (diagnosedClass == null) {
            current.copy(scans = current.scans + 1, abstained = current.abstained + 1)
        } else {
            val classCount = (current.classes[diagnosedClass] ?: 0) + 1
            current.copy(
                scans = current.scans + 1,
                classes = current.classes + (diagnosedClass to classCount),
            )
        }
        return pruned.copy(aquaDays = pruned.aquaDays + (key to next))
    }

    /** Build today's report. Pure: nothing is marked until [markReported]. */
    fun prepare(
        state: UsageState,
        today: LocalDate,
        inputs: UsageReportInputs,
        nowMillis: Long,
    ): PreparedReport {
        val pruned = prune(state, today)
        // The report is itself the consequence of an app start, so today is
        // always one of the active days, even when a retry is delivered on a
        // later day than the start that queued it.
        val active = pruned.activeDays.mapNotNull { parseDay(it) }.toSet() + today
        val aqua = pruned.aquaDays
            .mapNotNull { (day, counts) -> parseDay(day)?.let { it to counts } }
            .filter { (day, _) -> day.isBefore(today) }
            .sortedBy { (day, _) -> day }
            .takeLast(AQUA_DAYS_MAX)
        val body = UsageDailyRequest(
            schema = SCHEMA,
            appVersion = inputs.appVersion,
            appBuild = inputs.appBuild,
            androidApi = inputs.androidApi,
            signedIn = inputs.signedIn,
            locale = inputs.locale,
            firstInWeek = pruned.lastReportedWeek != isoWeek(today),
            firstInMonth = pruned.lastReportedMonth != yearMonth(today),
            activeDays7 = active.count { !it.isBefore(today.minusDays(WEEK_DAYS - 1L)) },
            activeDays28 = active.count { !it.isBefore(today.minusDays(ACTIVE_DAYS_KEPT - 1L)) },
            opensPrevDay = opensPrevDay(pruned, today),
            install = !pruned.installReported &&
                inputs.installTimes?.let { isFreshInstall(it, nowMillis) } == true,
            aquaDays = aqua.map { (day, counts) ->
                UsageAquaDay(
                    day = day.toString(),
                    scans = counts.scans.coerceIn(0, AQUA_COUNT_CAP),
                    abstained = counts.abstained.coerceIn(0, AQUA_COUNT_CAP),
                    classes = counts.classes
                        .filterKeys { classKeyPattern.matches(it) }
                        .mapValues { (_, n) -> n.coerceIn(0, AQUA_COUNT_CAP) },
                )
            },
        )
        return PreparedReport(today, body, aqua.map { (day, _) -> day.toString() }.toSet())
    }

    /** Apply a report the server accepted: the day, week and month count as
     *  reported, the install flag sticks and the sent Aqua days are dropped. */
    fun markReported(state: UsageState, report: PreparedReport): UsageState = state.copy(
        lastReportedDay = report.day.toString(),
        lastReportedWeek = isoWeek(report.day),
        lastReportedMonth = yearMonth(report.day),
        installReported = state.installReported || report.body.install,
        aquaDays = state.aquaDays - report.aquaDayKeys,
    )

    /** Fresh install: never updated, or first installed less than 7 days ago.
     *  An update of an old install keeps its old first-install time. */
    fun isFreshInstall(times: InstallTimes, nowMillis: Long): Boolean =
        times.firstInstallMillis == times.lastUpdateMillis ||
            nowMillis - times.firstInstallMillis < FRESH_INSTALL_WINDOW_MS

    /** The app's UI language as a report dimension: `en`, `ru` or `other`. */
    fun localeBucket(language: String?): String = when (language?.trim()?.lowercase()) {
        LOCALE_EN -> LOCALE_EN
        LOCALE_RU -> LOCALE_RU
        else -> LOCALE_OTHER
    }

    fun isoWeek(day: LocalDate): String {
        val week = day.get(IsoFields.WEEK_OF_WEEK_BASED_YEAR).toString().padStart(WEEK_DIGITS, '0')
        return "${day.get(IsoFields.WEEK_BASED_YEAR)}-W$week"
    }

    fun yearMonth(day: LocalDate): String = YearMonth.from(day).toString()

    /** App starts on the most recent active day before today, capped. */
    private fun opensPrevDay(state: UsageState, today: LocalDate): Int {
        val previous = state.activeDays
            .mapNotNull { parseDay(it) }
            .filter { it.isBefore(today) }
            .maxOrNull() ?: return 0
        return (state.opensByDay[previous.toString()] ?: 0).coerceIn(0, OPENS_CAP)
    }

    /** Drop what fell out of the windows (and anything unreadable or in the
     *  future after a clock change): active days older than 28 days, open
     *  counts of days no longer active, Aqua days older than 7 days. */
    private fun prune(state: UsageState, today: LocalDate): UsageState {
        val oldestActive = today.minusDays(ACTIVE_DAYS_KEPT - 1L)
        val activeDays = state.activeDays
            .mapNotNull { parseDay(it) }
            .filter { !it.isBefore(oldestActive) && !it.isAfter(today) }
            .distinct()
            .sorted()
            .takeLast(ACTIVE_DAYS_KEPT)
            .map { it.toString() }
        val activeSet = activeDays.toSet()
        val oldestAqua = today.minusDays(AQUA_DAYS_MAX.toLong())
        val aquaDays = state.aquaDays
            .mapNotNull { (day, counts) -> parseDay(day)?.let { it to counts } }
            .filter { (day, _) -> !day.isBefore(oldestAqua) && !day.isAfter(today) }
            .associate { (day, counts) -> day.toString() to counts }
        return state.copy(
            activeDays = activeDays,
            opensByDay = state.opensByDay.filterKeys { it in activeSet },
            aquaDays = aquaDays,
        )
    }

    private fun parseDay(value: String): LocalDate? = runCatching { LocalDate.parse(value) }.getOrNull()
}
