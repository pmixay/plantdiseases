package com.plantdiseases.app.util

import android.content.Context
import java.util.Calendar
import java.util.TimeZone

/**
 * Which hemisphere the phone is in, so season defaults (dormant months, feeding
 * season, flowering calendar, care-plan season) can be mirrored by six months
 * for the south. Every table in the app is written for the northern hemisphere;
 * an unknown region is northern, which is the behaviour before this helper.
 *
 * No permission and no network: it uses the latitude already cached for
 * community members ([RegionResolver.cachedRegion]) and the device time zone.
 */
object Hemisphere {

    private const val MONTHS = 12
    private const val HALF_YEAR = 6

    /** Server rule (`care_plan._current_growing_season`): March to October is growing. */
    private val NORTHERN_GROWING_MONTHS = 3..10

    private val SOUTHERN_ZONE_PREFIXES = listOf(
        "Australia/",
        "Antarctica/",
        "America/Argentina/",
        "Indian/Antananarivo",
        "Indian/Mauritius",
        "Indian/Reunion",
        "Indian/Comoro",
        "Indian/Mayotte",
    )

    private val SOUTHERN_ZONES = setOf(
        // Oceania
        "Pacific/Auckland",
        "Pacific/Chatham",
        "Pacific/Fiji",
        "Pacific/Tongatapu",
        "Pacific/Apia",
        "Pacific/Pago_Pago",
        "Pacific/Tahiti",
        "Pacific/Noumea",
        "Pacific/Norfolk",
        "Pacific/Port_Moresby",
        "NZ",
        "NZ-CHAT",
        // Southern and south-central Africa
        "Africa/Johannesburg",
        "Africa/Maseru",
        "Africa/Mbabane",
        "Africa/Windhoek",
        "Africa/Gaborone",
        "Africa/Harare",
        "Africa/Lusaka",
        "Africa/Maputo",
        "Africa/Blantyre",
        "Africa/Lubumbashi",
        "Africa/Luanda",
        "Africa/Dar_es_Salaam",
        // South America
        "America/Buenos_Aires",
        "America/Sao_Paulo",
        "America/Bahia",
        "America/Campo_Grande",
        "America/Cuiaba",
        "America/Santiago",
        "America/Punta_Arenas",
        "America/Montevideo",
        "America/Asuncion",
        "America/La_Paz",
        "America/Lima",
        "Atlantic/Stanley",
        "Pacific/Easter",
        "Brazil/East",
        "Chile/Continental",
        // Maritime south-east Asia below the equator
        "Asia/Jakarta",
        "Asia/Makassar",
        "Asia/Dili",
    )

    /**
     * Pure decision. A latitude wins when present (negative is southern); else the
     * time-zone id is looked up in a short explicit table; anything else is northern.
     */
    fun isSouthern(latitude: Double?, timeZoneId: String?): Boolean {
        if (latitude != null) return latitude < 0.0
        val id = timeZoneId?.trim().orEmpty()
        if (id.isEmpty()) return false
        return id in SOUTHERN_ZONES || SOUTHERN_ZONE_PREFIXES.any { id.startsWith(it) }
    }

    /** Android-facing: cached latitude (never triggers a location read) plus the device zone. */
    fun isSouthern(context: Context): Boolean {
        val latitude = runCatching { RegionResolver.cachedRegion(context)?.lat }.getOrNull()
        return isSouthern(latitude, TimeZone.getDefault().id)
    }

    /** Shifts a month 1-12 by six months. */
    fun mirrorMonth(month: Int): Int = (month - 1 + HALF_YEAR).mod(MONTHS) + 1

    /**
     * Shifts a month range by six months as (start, end) in 1-12. The result may wrap
     * the year end (March to September becomes September to March). A whole-year
     * range stays whole-year.
     */
    fun mirrorRange(months: IntRange): Pair<Int, Int> {
        if (months.first == 1 && months.last == MONTHS) return 1 to MONTHS
        return mirrorMonth(months.first) to mirrorMonth(months.last)
    }

    /** Rotates a 12-value list (January first) by six; any other size is returned unchanged. */
    fun <T> rotateYear(values: List<T>): List<T> =
        if (values.size != MONTHS) values else values.drop(HALF_YEAR) + values.take(HALF_YEAR)

    /**
     * Care-plan season for [CarePlanRequest.season]: `null` for a northern device (the
     * server picks from the date, as before), `"growing"` or `"dormant"` for a southern
     * one using the server's March to October rule mirrored.
     */
    fun carePlanSeason(southern: Boolean, month: Int): String? {
        if (!southern) return null
        return if (mirrorMonth(month) in NORTHERN_GROWING_MONTHS) "growing" else "dormant"
    }

    fun carePlanSeason(context: Context): String? =
        carePlanSeason(isSouthern(context), Calendar.getInstance().get(Calendar.MONTH) + 1)

    /** Water calculator default: October to February (northern) is the rest period. */
    fun defaultDormant(southern: Boolean, month: Int): Boolean {
        val m = if (southern) mirrorMonth(month) else month
        return m >= 10 || m <= 2
    }
}
