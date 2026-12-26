import Foundation

// Port of Android util/Hemisphere.kt. Every season table in the app is written for the northern
// hemisphere; a southern device mirrors it by six months. An unknown region is northern. The
// phone has no cached latitude (location is never stored), so the time zone decides.

enum Hemisphere {
  /// Server rule (`care_plan._current_growing_season`): March to October is growing.
  static let northernGrowing = 3...10

  static let southernPrefixes = [
    "Australia/",
    "Antarctica/",
    "America/Argentina/",
    "Indian/Antananarivo",
    "Indian/Mauritius",
    "Indian/Reunion",
    "Indian/Comoro",
    "Indian/Mayotte",
  ]
  static let southernZones: Set<String> = [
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
    "Asia/Jakarta",
    "Asia/Makassar",
    "Asia/Dili",
  ]

  /// A latitude wins when present (negative is southern); else the time-zone id is looked up
  /// in a short explicit table; anything else is northern.
  static func isSouthern(latitude: Double?, timeZoneID: String?) -> Bool {
    if let latitude { return latitude < 0 }
    let id = timeZoneID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if id.isEmpty { return false }
    return southernZones.contains(id) || southernPrefixes.contains { id.hasPrefix($0) }
  }

  /// This phone: its current time zone.
  static func isSouthern(timeZone: TimeZone = .current) -> Bool {
    isSouthern(latitude: nil, timeZoneID: timeZone.identifier)
  }

  /// Shifts a month 1-12 by six months.
  static func mirrorMonth(_ month: Int) -> Int { ((month - 1 + 6) % 12 + 12) % 12 + 1 }

  /// Shifts a month range by six months as (start, end); the result may wrap the year end. A
  /// whole-year range stays whole-year.
  static func mirrorRange(_ months: ClosedRange<Int>) -> (start: Int, end: Int) {
    if months.lowerBound == 1 && months.upperBound == 12 { return (1, 12) }
    return (mirrorMonth(months.lowerBound), mirrorMonth(months.upperBound))
  }

  /// Rotates a 12-value list (January first) by six; any other size is returned unchanged.
  static func rotateYear<T>(_ values: [T]) -> [T] {
    values.count == 12 ? Array(values.dropFirst(6)) + Array(values.prefix(6)) : values
  }

  /// The care-plan `season` for a request: nil for a northern device (the server picks from
  /// the date), "growing" or "dormant" for a southern one.
  static func carePlanSeason(southern: Bool, month: Int) -> String? {
    guard southern else { return nil }
    return northernGrowing.contains(mirrorMonth(month)) ? "growing" : "dormant"
  }

  static func carePlanSeason(
    now: Date = Date(), calendar: Calendar = .current, timeZone: TimeZone = .current
  ) -> String? {
    carePlanSeason(
      southern: isSouthern(timeZone: timeZone), month: calendar.component(.month, from: now))
  }

  /// Water calculator default: October to February (northern) is the rest period.
  static func defaultDormant(southern: Bool, month: Int) -> Bool {
    let m = southern ? mirrorMonth(month) : month
    return m >= 10 || m <= 2
  }
}
