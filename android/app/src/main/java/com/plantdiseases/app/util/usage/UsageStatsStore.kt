package com.plantdiseases.app.util.usage

import android.content.Context
import com.plantdiseases.app.util.AppJson
import java.time.Clock
import java.time.LocalDate
import java.time.ZoneOffset

/** Where the serialized [UsageState] lives. A seam so the rules can be tested
 *  without SharedPreferences. */
interface UsageStateStorage {
    fun read(): String?

    fun write(value: String)
}

/** The usage state in its own SharedPreferences file, one JSON value. The app
 *  disables backups, so the state (and its install flag) never moves to
 *  another device. */
class SharedPreferencesUsageStateStorage(context: Context) : UsageStateStorage {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override fun read(): String? = prefs.getString(KEY_STATE, null)

    override fun write(value: String) {
        prefs.edit().putString(KEY_STATE, value).commit()
    }

    private companion object {
        const val PREFS_NAME = "usage_stats_v1"
        const val KEY_STATE = "state"
    }
}

/**
 * Local store behind the anonymous daily usage report: applies [UsageLedger]'s
 * rules to the persisted [UsageState] with the current UTC date from [clock].
 * Every operation is one locked read-modify-write, so app starts, Aqua scans
 * and the worker can touch it from any thread.
 */
class UsageStatsStore(
    private val storage: UsageStateStorage,
    private val clock: Clock = Clock.systemUTC(),
) {
    private val lock = Any()

    /** The current UTC date. */
    fun today(): LocalDate = clock.instant().atZone(ZoneOffset.UTC).toLocalDate()

    /** Count an app start. True when today still needs its report. */
    fun recordAppStart(): Boolean = synchronized(lock) {
        val today = today()
        val next = UsageLedger.recordStart(load(), today)
        save(next)
        UsageLedger.needsReport(next, today)
    }

    /** Count one on-device scan for today. */
    fun recordAquaScan(classKey: String?, abstained: Boolean) {
        synchronized(lock) {
            save(UsageLedger.recordAquaScan(load(), today(), classKey, abstained))
        }
    }

    /** True once today's report was accepted by the server. */
    fun isReportedToday(): Boolean = synchronized(lock) {
        !UsageLedger.needsReport(load(), today())
    }

    /** Today's report, or null when it was already sent. Changes nothing. */
    fun prepareReport(inputs: UsageReportInputs): PreparedReport? = synchronized(lock) {
        val state = load()
        val today = today()
        if (!UsageLedger.needsReport(state, today)) {
            null
        } else {
            UsageLedger.prepare(state, today, inputs, clock.millis())
        }
    }

    /** Record that the server accepted [report]. Call only after a 2xx with
     *  `ok = true`. */
    fun markReported(report: PreparedReport) {
        synchronized(lock) {
            save(UsageLedger.markReported(load(), report))
        }
    }

    /** The stored state, for tests. */
    fun snapshot(): UsageState = synchronized(lock) { load() }

    private fun load(): UsageState {
        val raw = storage.read() ?: return UsageState()
        return runCatching { AppJson.decodeFromString(UsageState.serializer(), raw) }
            .getOrDefault(UsageState())
    }

    private fun save(state: UsageState) {
        storage.write(AppJson.encodeToString(UsageState.serializer(), state))
    }
}
