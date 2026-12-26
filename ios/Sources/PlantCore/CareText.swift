import Foundation

// Bilingual wording that logic produces: plural forms, "due in N days", the greeting. Kept in
// PlantCore so it is tested. Plain punctuation only (no middle dot, em dash or en dash).

enum CareText {
  enum Plural { case one, few, many }

  /// Russian plural category of a count (one, few, many; "other" reads as few or many).
  static func plural(_ n: Int, russian: Bool) -> Plural {
    guard russian else { return n == 1 ? .one : .many }
    let mod10 = abs(n) % 10
    let mod100 = abs(n) % 100
    if mod10 == 1 && mod100 != 11 { return .one }
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return .few }
    return .many
  }

  /// "1 day", "3 days", "1 день", "3 дня", "5 дней".
  static func days(_ n: Int, russian: Bool) -> String {
    switch (plural(n, russian: russian), russian) {
    case (.one, false): return "\(n) day"
    case (_, false): return "\(n) days"
    case (.one, true): return "\(n) день"
    case (.few, true): return "\(n) дня"
    case (.many, true): return "\(n) дней"
    }
  }

  /// "1 task", "2 tasks", "1 задача", "2 задачи", "5 задач".
  static func tasks(_ n: Int, russian: Bool) -> String {
    switch (plural(n, russian: russian), russian) {
    case (.one, false): return "\(n) task"
    case (_, false): return "\(n) tasks"
    case (.one, true): return "\(n) задача"
    case (.few, true): return "\(n) задачи"
    case (.many, true): return "\(n) задач"
    }
  }

  static func plants(_ n: Int, russian: Bool) -> String {
    switch (plural(n, russian: russian), russian) {
    case (.one, false): return "\(n) plant"
    case (_, false): return "\(n) plants"
    case (.one, true): return "\(n) растение"
    case (.few, true): return "\(n) растения"
    case (.many, true): return "\(n) растений"
    }
  }

  static func scans(_ n: Int, russian: Bool) -> String {
    switch (plural(n, russian: russian), russian) {
    case (.one, false): return "\(n) scan"
    case (_, false): return "\(n) scans"
    case (.one, true): return "\(n) скан"
    case (.few, true): return "\(n) скана"
    case (.many, true): return "\(n) сканов"
    }
  }

  /// "Overdue 2 days" style phrase of the next job of a plant: "Watering today",
  /// "Watering tomorrow", "Watering in 3 days", "Watering overdue by 2 days".
  static func due(_ title: String, days n: Int, russian: Bool) -> String {
    if russian {
      if n < 0 { return "\(title): просрочено на \(days(-n, russian: true))" }
      if n == 0 { return "\(title): сегодня" }
      if n == 1 { return "\(title): завтра" }
      return "\(title): через \(days(n, russian: true))"
    }
    if n < 0 { return "\(title) overdue by \(days(-n, russian: false))" }
    if n == 0 { return "\(title) today" }
    if n == 1 { return "\(title) tomorrow" }
    return "\(title) in \(days(n, russian: false))"
  }

  /// The greeting of the Home tab by hour of day (Android home_greeting_*).
  static func greeting(hour: Int, russian: Bool) -> String {
    switch hour {
    case 5...11: return russian ? "Доброе утро" : "Good morning"
    case 12...17: return russian ? "Добрый день" : "Good afternoon"
    case 18...22: return russian ? "Добрый вечер" : "Good evening"
    default: return russian ? "Ночная забота о растениях" : "Late-night plant care"
    }
  }

  /// "Every 3 days", "Каждые 3 дня" for an interval row.
  static func every(_ n: Int, russian: Bool) -> String {
    if !russian { return n == 1 ? "Every day" : "Every \(n) days" }
    return n == 1 ? "Каждый день" : "Каждые \(days(n, russian: true))"
  }

  /// "Last watered: 3 days ago" style relative day phrase for a past moment.
  static func ago(days n: Int, russian: Bool) -> String {
    if n <= 0 { return russian ? "сегодня" : "today" }
    if n == 1 { return russian ? "вчера" : "yesterday" }
    return russian ? "\(days(n, russian: true)) назад" : "\(days(n, russian: false)) ago"
  }

  /// Whole calendar days from `date` to `now`: 0 for today, 1 for yesterday, negative for a
  /// future date.
  static func daysSince(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Int {
    CareQueue.epochDay(of: now, calendar: calendar) - CareQueue.epochDay(of: date, calendar: calendar)
  }
}
