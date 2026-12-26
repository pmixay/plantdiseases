import Foundation

// Port of Android util/FertiliserGuide.kt: local feeding guidance per plant category, used
// when the server's care plan has no more than an interval. Every table is northern; a
// southern phone mirrors the feeding season by six months (Hemisphere).

struct FeedingGuide {
  /// Suggested NPK ratio, e.g. "5-10-10".
  let npk: String
  /// Percent of the label dose that suits this group indoors.
  let dosePercent: Int
  /// Weeks between feeds during active growth.
  let intervalWeeks: Int
  /// Months (1-12) in which to feed at all, northern calendar.
  let seasonMonths: ClosedRange<Int>
  /// Keys of `FeedingGuide.texts`.
  let soilKey: String
  let cautionKeys: [String]

  var intervalDays: Int { intervalWeeks * 7 }

  static func forCategory(_ category: PlantCategory) -> FeedingGuide {
    switch category {
    case .fruiting:
      return FeedingGuide(
        npk: "5-10-10", dosePercent: 50, intervalWeeks: 2, seasonMonths: 3...9,
        soilKey: "feed_soil_fruiting",
        cautionKeys: ["feed_caution_fruiting_nitrogen", "feed_caution_fruiting_calcium"])
    case .root:
      return FeedingGuide(
        npk: "3-8-10", dosePercent: 50, intervalWeeks: 3, seasonMonths: 3...8,
        soilKey: "feed_soil_root",
        cautionKeys: ["feed_caution_root_nitrogen", "feed_caution_root_fresh_manure"])
    case .leafy:
      return FeedingGuide(
        npk: "10-5-5", dosePercent: 50, intervalWeeks: 1, seasonMonths: 1...12,
        soilKey: "feed_soil_leafy",
        cautionKeys: ["feed_caution_leafy_nitrate", "feed_caution_leafy_harvest"])
    case .flowering:
      return FeedingGuide(
        npk: "10-30-20", dosePercent: 50, intervalWeeks: 2, seasonMonths: 3...10,
        soilKey: "feed_soil_flowering",
        cautionKeys: ["feed_caution_flowering_switch", "feed_caution_flowering_rest"])
    case .succulent:
      return FeedingGuide(
        npk: "2-7-7", dosePercent: 25, intervalWeeks: 6, seasonMonths: 4...8,
        soilKey: "feed_soil_succulent",
        cautionKeys: ["feed_caution_succulent_winter", "feed_caution_succulent_etiolation"])
    case .foliage:
      return FeedingGuide(
        npk: "3-1-2", dosePercent: 50, intervalWeeks: 4, seasonMonths: 3...10,
        soilKey: "feed_soil_foliage",
        cautionKeys: ["feed_caution_foliage_salt", "feed_caution_foliage_lowlight"])
    case .herb:
      return FeedingGuide(
        npk: "10-5-5", dosePercent: 50, intervalWeeks: 3, seasonMonths: 3...10,
        soilKey: "feed_soil_herb",
        cautionKeys: ["feed_caution_herb_aroma", "feed_caution_herb_edible"])
    }
  }

  /// Rules that hold for every houseplant.
  static let universalRuleKeys = [
    "feed_rule_never_dry", "feed_rule_never_sick", "feed_rule_after_repot", "feed_rule_flush",
    "feed_rule_cold",
  ]

  static func text(_ key: String, ru: Bool) -> String {
    guard let pair = texts[key] else { return "" }
    return ru ? pair.ru : pair.en
  }

  /// The feeding season for a phone in this hemisphere, as (start, end) months; it may wrap
  /// the year end.
  func season(southern: Bool) -> (start: Int, end: Int) {
    southern
      ? Hemisphere.mirrorRange(seasonMonths) : (seasonMonths.lowerBound, seasonMonths.upperBound)
  }

  /// Whether `month` (1-12) falls into the feeding season.
  func isFeedingSeason(month: Int, southern: Bool) -> Bool {
    let range = season(southern: southern)
    return range.start <= range.end
      ? (range.start...range.end).contains(month) : month >= range.start || month <= range.end
  }

  /// "Mar to Oct" / "Whole year" for display, with Android's wording of the months.
  func seasonLabel(southern: Bool, ru: Bool) -> String {
    let range = season(southern: southern)
    if range.start == 1 && range.end == 12 { return ru ? "Круглый год" : "Year-round" }
    let en = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    let ruNames = [
      "янв", "фев", "мар", "апр", "май", "июн", "июл", "авг", "сен", "окт", "ноя", "дек",
    ]
    let names = ru ? ruNames : en
    return names[range.start - 1] + (ru ? " - " : " to ") + names[range.end - 1]
  }
}
