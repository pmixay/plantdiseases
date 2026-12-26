import Foundation

// Android util/ReminderPresets.kt and the plant_reminders table, reduced to what the phone
// needs. Watering and feeding are first-class on the Plant (interval + last done); every other
// recurring job (a health check, misting, repotting, a custom one) is a CareReminder.

/// One entry of the reminder catalogue: a stable key, a system symbol and a bilingual name.
struct ReminderPreset: Equatable {
  let key: String
  let symbol: String
  let en: String
  let ru: String
  func label(ru russian: Bool) -> String { russian ? ru : en }
}

enum ReminderPresets {
  static let watering = "watering"
  static let fertilize = "fertilize"
  static let check = "check"
  static let custom = "custom"
  /// The three keys Android stores for its legacy fixed rows. They keep their spelling.
  static let legacy: Set<String> = [watering, check, fertilize]

  /// Picker order, as on Android: the legacy three first, the generic bell last.
  static let all: [ReminderPreset] = [
    ReminderPreset(key: watering, symbol: "drop", en: "Watering", ru: "Полив"),
    ReminderPreset(key: fertilize, symbol: "leaf", en: "Fertilizing", ru: "Удобрение"),
    ReminderPreset(key: check, symbol: "stethoscope", en: "Health check", ru: "Осмотр"),
    ReminderPreset(key: "mist", symbol: "cloud.drizzle", en: "Misting", ru: "Опрыскивание"),
    ReminderPreset(key: "rotate", symbol: "arrow.triangle.2.circlepath", en: "Rotate plant", ru: "Повернуть растение"),
    ReminderPreset(key: "repot", symbol: "shippingbox", en: "Repotting", ru: "Пересадка"),
    ReminderPreset(key: "prune", symbol: "scissors", en: "Pruning", ru: "Обрезка"),
    ReminderPreset(key: "clean", symbol: "sparkles", en: "Clean leaves", ru: "Протереть листья"),
    ReminderPreset(key: "light", symbol: "sun.max", en: "Light check", ru: "Проверка освещения"),
    ReminderPreset(key: "humidity", symbol: "humidity", en: "Humidity check", ru: "Проверка влажности"),
    ReminderPreset(key: "temperature", symbol: "thermometer.medium", en: "Temperature check", ru: "Проверка температуры"),
    ReminderPreset(key: custom, symbol: "bell", en: "Custom reminder", ru: "Своё напоминание"),
  ]

  /// What the "add reminder" picker offers on the phone: watering and feeding have their own
  /// rows on the plant, so they are not repeated here.
  static var addable: [ReminderPreset] { all.filter { $0.key != watering && $0.key != fertilize } }

  static func byKey(_ key: String?) -> ReminderPreset? { all.first { $0.key == key } }

  /// Unknown or free-form types fall back to the generic bell.
  static func preset(forType type: String?) -> ReminderPreset { byKey(type) ?? all[all.count - 1] }

  static func symbol(iconKey: String?, type: String?) -> String {
    byKey(iconKey)?.symbol ?? preset(forType: type).symbol
  }

  /// A non-blank custom label wins, otherwise the type's preset name.
  static func displayLabel(label: String?, type: String?, russian: Bool) -> String {
    let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? preset(forType: type).label(ru: russian) : trimmed
  }
}

/// A recurring care job other than watering and feeding.
struct CareReminder: Identifiable, Codable, Equatable {
  var id = UUID()
  /// A `ReminderPresets` key.
  var type: String
  var label: String?
  var note: String?
  var interval = 7
  var hour = 9
  var minute = 0
  var enabled = true
  /// Whether a notification is wanted; a reminder can also live in the calendar only.
  var notify = true
  /// The last time it was done, or when it was created. The next one is `interval` days later.
  var anchor = Date()
  /// The preset whose icon the row shows (Android's `icon` column); nil shows the type's.
  /// Optional so a garden.json written before it existed still decodes.
  var icon: String?

  func title(russian: Bool) -> String {
    ReminderPresets.displayLabel(label: label, type: type, russian: russian)
  }

  var symbol: String { ReminderPresets.symbol(iconKey: icon, type: type) }

  /// The preset key of the icon: the explicit icon, then the type's, then the bell.
  var iconKey: String { (ReminderPresets.byKey(icon) ?? ReminderPresets.preset(forType: type)).key }
}

/// One finished care action, kept per plant so the calendar can show it as done and the app
/// can suggest a better watering interval.
struct CareEvent: Codable, Equatable {
  /// "watering", "fertilize" or a `CareReminder.id` string.
  var item: String
  var at: Date
}
