import Foundation

// Ports of Android util/CareSchedule.kt and util/CareQueue.kt (the recurring half). Every
// function takes the Calendar (and so the time zone) as a parameter: the tests pass a fixed
// one, the app passes `.current`.

/// A calendar date without time or zone, the counterpart of java.time.LocalDate. Pure integer
/// arithmetic, so it is the same in every time zone.
struct CivilDate: Hashable, Comparable {
  let year: Int
  let month: Int
  let day: Int

  init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  /// The wall-clock date of `date` in `calendar`.
  init(_ date: Date, calendar: Calendar) {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
  }

  /// Days since 1970-01-01 (Howard Hinnant's days_from_civil).
  var epochDay: Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let shifted = month > 2 ? month - 3 : month + 9
    let doy = (153 * shifted + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
  }

  init(epochDay: Int) {
    let z = epochDay + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp < 10 ? mp + 3 : mp - 9
    self.init(year: yoe + era * 400 + (m <= 2 ? 1 : 0), month: m, day: d)
  }

  func plusDays(_ n: Int) -> CivilDate { CivilDate(epochDay: epochDay + n) }

  /// 1 = Monday ... 7 = Sunday.
  var weekday: Int {
    let shifted = epochDay + 3
    return ((shifted % 7) + 7) % 7 + 1
  }

  var lengthOfMonth: Int { CivilDate.length(year: year, month: month) }

  static func length(year: Int, month: Int) -> Int {
    switch month {
    case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
  }

  static func < (a: CivilDate, b: CivilDate) -> Bool { a.epochDay < b.epochDay }

  /// Local midnight of this date in `calendar` (noon is used to find the day, so a missing
  /// midnight on a daylight-saving change is not a problem).
  func start(in calendar: Calendar) -> Date {
    let noon = DateComponents(year: year, month: month, day: day, hour: 12)
    let anchor = calendar.date(from: noon) ?? Date(timeIntervalSince1970: Double(epochDay) * 86400)
    return calendar.startOfDay(for: anchor)
  }
}

/// A year and a month, the counterpart of java.time.YearMonth.
struct YearMonth: Hashable, Comparable {
  let year: Int
  let month: Int

  init(year: Int, month: Int) {
    self.year = year
    self.month = month
  }

  init(_ date: CivilDate) { self.init(year: date.year, month: date.month) }

  func plusMonths(_ n: Int) -> YearMonth {
    let index = year * 12 + (month - 1) + n
    let y = Int((Double(index) / 12).rounded(.down))
    return YearMonth(year: y, month: index - y * 12 + 1)
  }

  var firstDay: CivilDate { CivilDate(year: year, month: month, day: 1) }
  var lengthOfMonth: Int { CivilDate.length(year: year, month: month) }
  var lastDay: CivilDate { CivilDate(year: year, month: month, day: lengthOfMonth) }

  static func < (a: YearMonth, b: YearMonth) -> Bool {
    (a.year, a.month) < (b.year, b.month)
  }
}

enum CareSchedule {
  static let day: TimeInterval = 86_400

  /// Wall-clock due time `intervalDays` after `anchor`: calendar day arithmetic keeps
  /// `hour:minute` stable across daylight-saving changes (CareSchedule.scheduledDueAt).
  static func scheduledDueAt(
    anchor: Date, intervalDays: Int, hour: Int, minute: Int, calendar: Calendar = .current
  ) -> Date {
    guard let shifted = calendar.date(byAdding: .day, value: max(1, intervalDays), to: anchor)
    else { return anchor }
    let day = calendar.dateComponents([.year, .month, .day], from: shifted)
    let parts = DateComponents(
      year: day.year, month: day.month, day: day.day, hour: hour, minute: minute, second: 0)
    return calendar.date(from: parts) ?? shifted
  }

  /// True when `dueAt` has genuinely passed. Whole-day truncation must not be used here:
  /// something due within the next 24 hours would read as overdue before it arrived.
  static func isOverdue(_ dueAt: Date, now: Date) -> Bool { dueAt <= now }

  /// Seconds until the next wall-clock `hour:minute`; tomorrow when it has already passed
  /// today (CareSchedule.initialDelayMs).
  static func initialDelay(
    hour: Int, minute: Int, now: Date, calendar: Calendar = .current
  ) -> TimeInterval {
    let today = calendar.dateComponents([.year, .month, .day], from: now)
    var parts = DateComponents(
      year: today.year, month: today.month, day: today.day, hour: hour, minute: minute, second: 0)
    var target = calendar.date(from: parts) ?? now
    if target <= now {
      parts.day = (parts.day ?? 1) + 1
      target = calendar.date(from: parts) ?? target.addingTimeInterval(day)
    }
    return max(0, target.timeIntervalSince(now))
  }

  /// Seconds until the reminder should next fire after the care action just happened:
  /// `intervalDays` ahead at `hour:minute` (CareSchedule.delayAfterCareMs).
  static func delayAfterCare(
    hour: Int, minute: Int, intervalDays: Int, now: Date, calendar: Calendar = .current
  ) -> TimeInterval {
    let target = scheduledDueAt(
      anchor: now, intervalDays: intervalDays, hour: hour, minute: minute, calendar: calendar)
    return max(0, target.timeIntervalSince(now))
  }
}

/// The projection of recurring care into dated tasks (CareQueue.project and friends).
enum CareQueue {
  static let maxOccurrences = 400

  struct Reminder: Equatable {
    var id: String
    var plantID: UUID
    /// A reminder preset key: "watering", "fertilize", "check", "mist", ...
    var type: String
    var title: String
    var intervalDays: Int
    var hour: Int
    var minute: Int
    var enabled: Bool
    /// The last care (or the creation time). Occurrence 0 is one full interval later.
    var anchor: Date
  }

  /// A completed occurrence: the reminder it belongs to and the local calendar day it was
  /// done on. Keyed by reminder, never by type: a plant may hold several of one type.
  struct DoneEvent: Hashable {
    var plantID: UUID
    var reminderID: String
    var epochDay: Int
  }

  struct Occurrence: Equatable, Identifiable {
    enum Status { case pending, done, skipped }
    var reminderID: String
    var plantID: UUID
    var type: String
    var title: String
    var dueAt: Date
    var status: Status
    var id: String { "\(reminderID)@\(Int(dueAt.timeIntervalSince1970))" }
  }

  struct DayState: Equatable {
    var pending: Int
    var overdue: Int
    var done: Int
  }

  /// Local calendar day number of `date` (days since 1970-01-01 as the wall clock shows).
  static func epochDay(of date: Date, calendar: Calendar) -> Int {
    CivilDate(date, calendar: calendar).epochDay
  }

  /// Local midnight of `epochDay`, the inverse of `epochDay(of:calendar:)`.
  static func dayStart(_ epochDay: Int, calendar: Calendar) -> Date {
    CivilDate(epochDay: epochDay).start(in: calendar)
  }

  /// Every occurrence of every enabled reminder due in `[from, to)`.
  static func project(
    _ reminders: [Reminder], done: [DoneEvent] = [], from: Date, to: Date, calendar: Calendar
  ) -> [Occurrence] {
    var tasks = [Occurrence]()
    for reminder in reminders where reminder.enabled {
      tasks += occurrences(reminder, done: done, from: from, to: to, calendar: calendar)
    }
    return tasks
  }

  private static func occurrences(
    _ reminder: Reminder, done: [DoneEvent], from: Date, to: Date, calendar: Calendar
  ) -> [Occurrence] {
    let days = Set(
      done.filter { $0.plantID == reminder.plantID && $0.reminderID == reminder.id }.map(
        \.epochDay))
    let step = TimeInterval(max(1, reminder.intervalDays)) * CareSchedule.day
    let first = dueAt(reminder, occurrence: 0, calendar: calendar)
    // Jump to the first occurrence that can land in the window; one back so a DST-shifted
    // occurrence is not skipped. The cap is relative to the window, not to occurrence 0.
    let startIndex =
      from <= first ? 0 : max(0, Int((from.timeIntervalSince(first) / step).rounded(.towardZero)) - 1)
    let span = Int((to.timeIntervalSince(from) / step).rounded(.towardZero))
    let maxIndex = startIndex + span + 2
    var result = [Occurrence]()
    var index = startIndex
    while index <= maxIndex && index - startIndex < maxOccurrences {
      let due = dueAt(reminder, occurrence: index, calendar: calendar)
      if due >= to { break }
      if due >= from {
        let isDone = days.contains(epochDay(of: due, calendar: calendar))
        result.append(task(reminder, due: due, status: isDone ? .done : .pending))
      }
      index += 1
    }
    return result
  }

  /// Occurrence N is the anchor shifted N + 1 intervals, set to the reminder's wall-clock time.
  static func dueAt(_ reminder: Reminder, occurrence: Int, calendar: Calendar) -> Date {
    let count = min(Int(Int32.max), max(1, reminder.intervalDays) * (occurrence + 1))
    return CareSchedule.scheduledDueAt(
      anchor: reminder.anchor, intervalDays: count, hour: reminder.hour, minute: reminder.minute,
      calendar: calendar)
  }

  private static func task(_ reminder: Reminder, due: Date, status: Occurrence.Status) -> Occurrence {
    Occurrence(
      reminderID: reminder.id, plantID: reminder.plantID, type: reminder.type,
      title: reminder.title, dueAt: due, status: status)
  }

  /// The most recent occurrence strictly before `cutoff`, or nil when occurrence 0 has not
  /// happened yet: one current action per recurring reminder instead of years of missed ones.
  static func latestOccurrence(
    before cutoff: Date, _ reminder: Reminder, calendar: Calendar
  ) -> Occurrence? {
    let first = dueAt(reminder, occurrence: 0, calendar: calendar)
    guard reminder.enabled, first < cutoff else { return nil }
    let step = TimeInterval(max(1, reminder.intervalDays)) * CareSchedule.day
    var occurrence = max(0, Int(((cutoff.timeIntervalSince(first) - 1) / step).rounded(.towardZero)))
    while occurrence > 0 && dueAt(reminder, occurrence: occurrence, calendar: calendar) >= cutoff {
      occurrence -= 1
    }
    while dueAt(reminder, occurrence: occurrence + 1, calendar: calendar) < cutoff {
      occurrence += 1
    }
    return task(
      reminder, due: dueAt(reminder, occurrence: occurrence, calendar: calendar), status: .pending)
  }

  /// Tasks due on the calendar day that starts at `dayStart`, by time of day then title.
  static func forDay(_ tasks: [Occurrence], dayStart: Date, calendar: Calendar) -> [Occurrence] {
    let end = CareQueue.dayStart(epochDay(of: dayStart, calendar: calendar) + 1, calendar: calendar)
    return tasks.filter { $0.dueAt >= dayStart && $0.dueAt < end }
      .sorted { ($0.dueAt, $0.title) < ($1.dueAt, $1.title) }
  }

  /// Per day roll-up for a month grid. A day without tasks has no entry.
  static func monthSummary(
    _ tasks: [Occurrence], from: Date, to: Date, now: Date, calendar: Calendar
  ) -> [Int: DayState] {
    var summary = [Int: DayState]()
    for task in tasks where task.dueAt >= from && task.dueAt < to {
      let key = epochDay(of: task.dueAt, calendar: calendar)
      var state = summary[key] ?? DayState(pending: 0, overdue: 0, done: 0)
      switch task.status {
      case .done: state.done += 1
      case .skipped: break
      case .pending:
        if task.dueAt <= now { state.overdue += 1 } else { state.pending += 1 }
      }
      summary[key] = state
    }
    return summary
  }
}
