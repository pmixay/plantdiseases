import Foundation

/// What the care plan card shows for one plan (Android `CarePlanCardView`): the four pills, the
/// note, the follow-up and the sections of the details panel, in Android's order. The view only
/// renders this.
struct CarePlanContent: Equatable {
  enum Watering: Equatable { case days(Int), asNeeded, unknown }
  enum Light: Equatable { case low, medium, bright, direct }
  /// A watering method the server names by key, or its own words.
  enum Method: Equatable { case bottomWater, bottomWaterSoak, letTopInchDry, soakAndDrain, text(String) }
  enum SetupLabel: Equatable { case placement, soilMix, npk, fertiliseHowto, wateringMethod, acclimation }
  enum SetupValue: Equatable { case text(String), fertiliseHowto, method(Method) }
  struct SetupRow: Equatable {
    let label: SetupLabel
    let value: SetupValue
  }
  struct Checkpoint: Equatable {
    let day: Int
    let text: String
  }

  let watering: Watering
  let fertiliseWeeks: Int
  let light: Light
  /// The humidity target as the server wrote it, "-" when it sent none.
  let humidity: String
  let note: String?
  let followUpDays: Int
  // The details panel, most actionable first.
  let redFlags: [String]
  let lux: (min: Int, max: Int)?
  let humidityRange: (min: Int, max: Int)?
  /// Day and night ranges; either may be missing.
  let temperatureDay: (Int, Int)?
  let temperatureNight: (Int, Int)?
  let treatment: [String]
  let sanitation: [String]
  let isolation: Bool
  let setup: [SetupRow]
  let checkpoints: [Checkpoint]
  let seasonNote: String?

  init(_ plan: ScanCarePlan) {
    if plan.asNeeded {
      watering = .asNeeded
    } else if let days = plan.wateringDays {
      watering = .days(days)
    } else {
      watering = .unknown
    }
    fertiliseWeeks = plan.fertilise_weeks ?? 0
    light = Self.light(plan.light_tier)
    let humidity = plan.humidity_target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.humidity = humidity.isEmpty ? "-" : humidity
    let note = plan.key_action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.note = note.isEmpty ? nil : note
    followUpDays = plan.follow_up_days ?? 14
    redFlags = Self.items(plan.red_flags)
    if let band = plan.light_lux_target, band.known {
      lux = (band.min ?? 0, band.max ?? 0)
    } else {
      lux = nil
    }
    if let band = plan.humidity_band, band.known {
      humidityRange = (band.min ?? 0, band.max ?? 0)
    } else {
      humidityRange = nil
    }
    temperatureDay = Self.pair(plan.temperature?.day)
    temperatureNight = Self.pair(plan.temperature?.night)
    treatment = Self.items(plan.treatment)
    sanitation = Self.items(plan.sanitation)
    isolation = plan.isolation == true
    setup = Self.setup(plan)
    checkpoints = (plan.checkpoints ?? []).compactMap { point in
      let text = point.check?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return text.isEmpty ? nil : Checkpoint(day: point.day ?? 0, text: text)
    }
    let season = plan.season_note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    seasonNote = season.isEmpty ? nil : season
  }

  var hasClimate: Bool { lux != nil || humidityRange != nil || hasTemperature }
  var hasTemperature: Bool { temperatureDay != nil || temperatureNight != nil }

  /// Whether "Show details" has anything to reveal.
  var hasDetails: Bool {
    !redFlags.isEmpty || hasClimate || !treatment.isEmpty || !sanitation.isEmpty || isolation
      || !setup.isEmpty || !checkpoints.isEmpty || seasonNote != nil
  }

  static func light(_ tier: String?) -> Light {
    switch tier {
    case "low_light": return .low
    case "medium_light": return .medium
    case "direct_sun": return .direct
    default: return .bright
    }
  }

  static func method(_ raw: String) -> Method {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "bottom_water": return .bottomWater
    case "bottom_water_soak": return .bottomWaterSoak
    case "let_top_inch_dry": return .letTopInchDry
    case "soak_and_drain": return .soakAndDrain
    default: return .text(raw)
    }
  }

  /// Placement, soil, NPK, how to feed, watering method and acclimation: Android's "Setup".
  static func setup(_ plan: ScanCarePlan) -> [SetupRow] {
    var rows = [SetupRow]()
    func text(_ value: String?) -> String? {
      let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return clean.isEmpty ? nil : clean
    }
    if let value = text(plan.placement) { rows.append(SetupRow(label: .placement, value: .text(value))) }
    if let value = text(plan.soil_mix) { rows.append(SetupRow(label: .soilMix, value: .text(value))) }
    if let value = text(plan.fertiliser_npk) { rows.append(SetupRow(label: .npk, value: .text(value))) }
    if (plan.fertilise_weeks ?? 0) > 0 {
      rows.append(SetupRow(label: .fertiliseHowto, value: .fertiliseHowto))
    }
    if let value = text(plan.watering_method) {
      rows.append(SetupRow(label: .wateringMethod, value: .method(method(value))))
    }
    if let value = text(plan.acclimation) {
      rows.append(SetupRow(label: .acclimation, value: .text(value)))
    }
    return rows
  }

  /// The species a subtitle may name: nil for a blank or "unknown" species.
  static func species(_ raw: String?) -> String? {
    let clean = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return clean.isEmpty || clean.lowercased() == "unknown" ? nil : clean
  }

  private static func items(_ list: [String]?) -> [String] {
    (list ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  }

  private static func pair(_ list: [Int]?) -> (Int, Int)? {
    guard let list, list.count == 2 else { return nil }
    return (list[0], list[1])
  }

  static func == (a: CarePlanContent, b: CarePlanContent) -> Bool {
    a.watering == b.watering && a.fertiliseWeeks == b.fertiliseWeeks && a.light == b.light
      && a.humidity == b.humidity && a.note == b.note && a.followUpDays == b.followUpDays
      && a.redFlags == b.redFlags && a.lux?.min == b.lux?.min && a.lux?.max == b.lux?.max
      && a.humidityRange?.min == b.humidityRange?.min && a.humidityRange?.max == b.humidityRange?.max
      && a.temperatureDay?.0 == b.temperatureDay?.0 && a.temperatureDay?.1 == b.temperatureDay?.1
      && a.temperatureNight?.0 == b.temperatureNight?.0
      && a.temperatureNight?.1 == b.temperatureNight?.1 && a.treatment == b.treatment
      && a.sanitation == b.sanitation && a.isolation == b.isolation && a.setup == b.setup
      && a.checkpoints == b.checkpoints && a.seasonNote == b.seasonNote
  }
}

/// The facts and guidance the species page computes on the phone (Android `PlantFacts`,
/// `PlantTips`, the toxicity card).
enum SpeciesFacts {
  /// Care difficulty: 1 easy, 2 moderate, 3 demanding.
  static func difficulty(_ plan: ScanCarePlan?, category: PlantCategory) -> Int {
    guard let plan else { return category == .succulent ? 1 : 2 }
    var score = 0
    if let days = plan.asNeeded ? nil : plan.wateringDays {
      if days <= 3 { score += 2 } else if days <= 5 { score += 1 }
    }
    let humidityMin = plan.humidity_band?.min ?? 0
    if humidityMin >= 55 { score += 2 } else if humidityMin >= 45 { score += 1 }
    if let day = plan.temperature?.day, day.count >= 2, (1...8).contains(day[1] - day[0]) {
      score += 1
    }
    if category == .succulent { score -= 2 }
    if category == .foliage { score -= 1 }
    if score <= 0 { return 1 }
    return score <= 2 ? 2 : 3
  }

  /// The Android string array of growing tips for a category.
  static func tipsArray(_ category: PlantCategory) -> String {
    switch category {
    case .fruiting: return "tips_fruiting"
    case .root: return "tips_root"
    case .leafy: return "tips_leafy"
    case .flowering: return "tips_flowering"
    case .succulent: return "tips_succulent"
    case .foliage: return "tips_foliage"
    case .herb: return "tips_herb"
    }
  }

  /// The tips the care plan gives for this one plant: key action, placement, acclimation,
  /// watering method, in that order.
  static func planTips(_ plan: ScanCarePlan) -> [String] {
    [plan.key_action, plan.placement, plan.acclimation, plan.watering_method]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  /// The pet card shows only when the server pinned toxicity to the species.
  static func showsToxicity(_ plan: ScanCarePlan?) -> Bool { plan?.toxicity_source == "db" }

  /// The animal words of the toxicity text, in Android's order of the list.
  enum Animal: Equatable { case cats, dogs, horses, other(String) }
  static func animals(_ list: [String]?) -> [Animal] {
    (list ?? []).map { word in
      switch word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      case "cats", "cat": return .cats
      case "dogs", "dog": return .dogs
      case "horses", "horse": return .horses
      default: return .other(word)
      }
    }
  }

  /// The common problems are capped at this many rows behind "Show all".
  static let collapsedProblems = 2

  /// The Wikipedia text with a note when it describes the genus (Android displayExtract).
  enum Extract: Equatable { case plain(String), genus(String, title: String?) }
  static func extract(_ info: SpeciesInfo) -> Extract? {
    let text = info.extract?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !text.isEmpty else { return nil }
    guard info.level == "genus" else { return .plain(text) }
    let title = info.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return .genus(text, title: title.isEmpty ? nil : title)
  }
}
