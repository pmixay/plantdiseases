import Foundation

// Port of Android ui/camera/PlantTypes.kt and WateringHeuristic.kt (the Water Calculator's
// presets), the adaptive interval suggestion of PlantRepository, and the care-plan answer
// that sets a plant's watering and feeding interval.

/// The five plant types the watering estimate is tabled for, in Android's order.
enum WateringType: Int, CaseIterable {
  case general, succulent, tropical, fern, vegetable

  func name(ru: Bool) -> String {
    switch self {
    case .general: return ru ? "Обычное" : "General"
    case .succulent: return ru ? "Суккулент" : "Succulent"
    case .tropical: return ru ? "Тропическое" : "Tropical"
    case .fern: return ru ? "Папоротник" : "Fern"
    case .vegetable: return ru ? "Овощ или трава" : "Vegetable or herb"
    }
  }

  /// Heuristic genus to type mapping (PlantTypes.fromName).
  static func from(scientificName: String) -> WateringType {
    let trimmed = scientificName.trimmingCharacters(in: .whitespacesAndNewlines)
    let genus = (trimmed.split(separator: " ").first.map(String.init) ?? "").lowercased()
    switch genus {
    case "echeveria", "sedum", "crassula", "aloe", "haworthia", "kalanchoe", "sansevieria",
      "agave", "lithops", "euphorbia":
      return .succulent
    case "monstera", "philodendron", "epipremnum", "pothos", "calathea", "maranta",
      "spathiphyllum", "anthurium", "ficus", "syngonium", "alocasia", "dieffenbachia",
      "dracaena", "schefflera", "begonia", "peperomia", "saintpaulia":
      return .tropical
    case "nephrolepis", "adiantum", "asplenium", "platycerium", "pteris", "davallia",
      "polystichum":
      return .fern
    case "solanum", "capsicum", "lactuca", "ocimum", "mentha", "petroselinum":
      return .vegetable
    default:
      return .general
    }
  }
}

enum WateringLight: Int, CaseIterable {
  case low, medium, bright
  func name(ru: Bool) -> String {
    switch self {
    case .low: return ru ? "Слабое" : "Low"
    case .medium: return ru ? "Среднее" : "Medium"
    case .bright: return ru ? "Яркое" : "Bright"
    }
  }
}

enum WateringAdvice {
  static let minPot = 6
  static let maxPot = 40
  static let defaultPot = 15
  private static let heightFactor = 0.7
  private static let waterFraction: [Double] = [0.15, 0.08, 0.18, 0.22, 0.20]
  private static let baseDays: [Double] = [7, 14, 6, 4, 3]
  private static let lightFactor: [Double] = [1.3, 1.0, 0.8]

  struct Estimate: Equatable {
    var milliliters: Int
    var days: Int
  }

  /// Millilitres per watering and the interval in days (WateringHeuristic.compute). The
  /// dormant season stretches the interval by half.
  static func estimate(
    potDiameter: Int, type: WateringType, light: WateringLight, dormant: Bool
  ) -> Estimate {
    let d = Double(min(maxPot, max(minPot, potDiameter)))
    let radius = d / 2
    let soil = Double.pi * radius * radius * (d * heightFactor)
    let rawMl = Int((soil * waterFraction[type.rawValue]).rounded())
    let ml = min(2000, max(30, (rawMl + 5) / 10 * 10))
    let size = (d / Double(defaultPot)).squareRoot()
    let season = dormant ? 1.5 : 1.0
    let raw = baseDays[type.rawValue] * lightFactor[light.rawValue] * season * size
    return Estimate(milliliters: ml, days: min(30, max(1, Int(raw.rounded()))))
  }

  /// A proposed interval change from how the plant is really watered.
  struct Suggestion: Equatable {
    var current: Int
    var proposed: Int
    var meanGapDays: Double
    var samples: Int
  }

  /// Looks at the last finished waterings, compares the mean gap with the interval and, when
  /// the owner is consistently early or late by a day or more, proposes a change of at most
  /// one day (PlantRepository.adaptiveWateringSuggestion). It never edits the interval itself.
  static func suggestion(
    log: [CareEvent], interval: Int, minSamples: Int = 5, threshold: Double = 1,
    maxStep: Int = 1
  ) -> Suggestion? {
    let waterings = log.filter { $0.item == ReminderPresets.watering }.sorted { $0.at > $1.at }
      .prefix(minSamples * 2).sorted { $0.at < $1.at }
    guard waterings.count >= minSamples else { return nil }
    let gaps = zip(waterings, waterings.dropFirst()).map {
      $1.at.timeIntervalSince($0.at) / CareSchedule.day
    }
    guard !gaps.isEmpty else { return nil }
    let mean = gaps.reduce(0, +) / Double(gaps.count)
    let delta = mean - Double(interval)
    guard abs(delta) >= threshold else { return nil }
    let step = min(maxStep, max(-maxStep, Int(delta.rounded(.towardZero))))
    let proposed = min(30, max(1, interval + step))
    guard proposed != interval else { return nil }
    return Suggestion(
      current: interval, proposed: proposed, meanGapDays: mean, samples: gaps.count + 1)
  }
}

/// The answer of `POST care-plan` that a plant's schedule is built from. Only the fields the
/// phone reads; `watering_days` is an interval or the string "as_needed".
struct CareAdvice: Decodable {
  let species: String?
  let watering_days: Plan.Days?
  let fertilise_weeks: Int?
  let humidity_target: String?
  let key_action: String?
  let season: String?
  let season_note: String?
  let light_tier: String?

  /// The request body for a species' general care. `purpose: species` is never metered, and
  /// `season` is sent only from a southern-hemisphere phone.
  static func request(
    species: String, locale: String, season: String?, light: String = "bright_indirect"
  ) -> [String: Any] {
    var body: [String: Any] = [
      "disease": "healthy", "species": species, "light": light, "locale": locale,
      "purpose": "species",
    ]
    if let season { body["season"] = season }
    return body
  }

  /// A watering interval in days, clamped as Android clamps its reminders (1 to 30). Nil for
  /// "as needed" and for an answer without one.
  var wateringInterval: Int? {
    guard case .interval(let days)? = watering_days else { return nil }
    return min(30, max(1, days))
  }

  var wateringAsNeeded: Bool {
    if case .asNeeded? = watering_days { return true }
    return false
  }

  /// A feeding interval in days from the weeks of the plan (at most 90 days); nil for none.
  var feedingInterval: Int? {
    guard let weeks = fertilise_weeks, weeks > 0 else { return nil }
    return min(90, weeks * 7)
  }

  /// The "check" interval Android derives: half the watering cadence, between 3 and 14 days.
  var checkInterval: Int {
    min(14, max(3, (wateringInterval ?? 7) / 2))
  }
}
