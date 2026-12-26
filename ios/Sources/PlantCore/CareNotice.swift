import Foundation

struct CareSnooze: Codable, Equatable {
  let source: String
  let date: Date
}

/// One future firing. The anchor identifies the schedule that issued the action.
/// Completing the job invalidates all its old buttons, even after a restart.
struct CareNotice: Equatable {
  enum Action: String { case done = "care.done", snooze = "care.snooze" }

  let plantID: UUID
  let title: String
  let row: ReminderRow
  let anchor: Date
  let date: Date

  var id: String {
    let version = anchor.timeIntervalSinceReferenceDate.bitPattern
    return "care.v2.\(plantID.uuidString).\(row.id).\(version).\(Int(date.timeIntervalSince1970))"
  }
}

enum CareNoticePlanner {
  static let budget = 60

  /// One cursor per enabled job. Jump over missed intervals in local days, then
  /// use the calendar's own projection for every wall-clock time, including DST.
  private struct Cursor {
    let name: String
    let row: ReminderRow
    let job: CareQueue.Reminder
    var index: Int
    var regular: Date
    var snooze: Date?

    var next: Date { min(regular, snooze ?? regular) }

    mutating func take(calendar: Calendar) -> CareNotice {
      let date = next
      // An exact tie needs only one alert.
      if snooze == date { snooze = nil }
      if regular == date {
        index += 1
        regular = CareQueue.dueAt(job, occurrence: index, calendar: calendar)
      }
      return CareNotice(plantID: job.plantID, title: name, row: row, anchor: job.anchor, date: date)
    }
  }

  static func plan(_ garden: Garden, now: Date, calendar: Calendar = .current) -> [CareNotice] {
    var cursors = [Cursor]()
    let today = calendar.startOfDay(for: now)
    for plant in garden.plants {
      var rows = Dictionary(
        plant.reminderRows.filter(\.enabled).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      for job in plant.careJobs() where job.enabled {
        guard let row = rows.removeValue(forKey: job.id) else { continue }
        let days = calendar.dateComponents(
          [.day], from: calendar.startOfDay(for: job.anchor), to: today).day ?? 0
        var index = max(0, days / max(1, job.intervalDays) - 1)
        var date = CareQueue.dueAt(job, occurrence: index, calendar: calendar)
        if date <= now {
          index += 1
          date = CareQueue.dueAt(job, occurrence: index, calendar: calendar)
        }
        let snooze = plant.snoozes?[job.id]?.date
        cursors.append(Cursor(
          name: plant.name, row: row, job: job, index: index, regular: date,
          snooze: snooze.flatMap { $0 > now ? $0 : nil }))
      }
    }

    // Reserve the earliest firing of each plant, even one whose only job is
    // weeks away. Fill the rest in chronological order across all jobs.
    var result = [CareNotice]()
    var covered = Set<UUID>()
    let order = cursors.indices.sorted { cursors[$0].next < cursors[$1].next }
    for i in order where covered.insert(cursors[i].job.plantID).inserted {
      result.append(cursors[i].take(calendar: calendar))
      if result.count == budget { break }
    }
    while result.count < budget,
      let i = cursors.indices.min(by: { cursors[$0].next < cursors[$1].next })
    {
      result.append(cursors[i].take(calendar: calendar))
    }
    return result.sorted { $0.date < $1.date }
  }

  /// Also retire the original watering.<plant> and care.<plant>.<job>.<index>
  /// requests, including those for plants that no longer exist.
  static func obsolete(pending: [String], keeping: Set<String>) -> [String] {
    pending.filter { id in
      if keeping.contains(id) { return false }
      if id.hasPrefix("care.v2.") { return true }
      let parts = id.split(separator: ".")
      guard parts.count >= 2, UUID(uuidString: String(parts[1])) != nil else { return false }
      return (parts[0] == "watering" && parts.count == 2) || (parts[0] == "care" && parts.count == 4)
    }
  }
}

extension Garden {
  /// Validate against the live garden, independently of the current planning
  /// window. The user can respond hours or days after delivery.
  mutating func respond(to id: String, action: CareNotice.Action, now: Date) -> Bool {
    let parts = id.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 6, parts[0] == "care", parts[1] == "v2",
      let plantID = UUID(uuidString: String(parts[2])),
      let i = plants.firstIndex(where: { $0.id == plantID }),
      let job = plants[i].careJobs().first(where: { $0.id == parts[3] && $0.enabled }),
      plants[i].reminderRows.contains(where: { $0.id == job.id && $0.enabled }),
      UInt64(parts[4]) == job.anchor.timeIntervalSinceReferenceDate.bitPattern,
      let fired = Int(parts[5]), fired <= Int(now.timeIntervalSince1970)
    else { return false }

    switch action {
    case .done:
      complete(job: job.id, of: plantID, at: now)
    case .snooze:
      guard plants[i].snoozes?[job.id]?.source != id else { return false }
      if plants[i].snoozes == nil { plants[i].snoozes = [:] }
      // Calendar triggers and identifiers have second precision.
      let seconds = (now.timeIntervalSince1970 + CareSchedule.day).rounded(.up)
      plants[i].snoozes?[job.id] = CareSnooze(source: id, date: Date(timeIntervalSince1970: seconds))
    }
    return true
  }
}

/// One writer from pending snapshot through final add. A change during an
/// await queues a fresh read of the garden. All callers can await the drain.
@MainActor
final class CareRefreshQueue {
  private var running: Task<Void, Never>?
  private var pending: (@MainActor () async -> Void)?

  @discardableResult
  func request(_ reconcile: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    pending = reconcile
    if let running { return running }
    let task = Task {
      while let next = pending {
        pending = nil
        await next()
      }
      running = nil
    }
    running = task
    return task
  }
}

struct RoomPreset: Equatable {
  let key: String
  let en: String
  let ru: String
  func label(ru russian: Bool) -> String { russian ? ru : en }
}

/// Suggested room names (Android RoomPresets); a room is any text, a preset only seeds it.
enum RoomPresets {
  static let all = [
    RoomPreset(key: "living", en: "Living room", ru: "Гостиная"),
    RoomPreset(key: "bedroom", en: "Bedroom", ru: "Спальня"),
    RoomPreset(key: "kitchen", en: "Kitchen", ru: "Кухня"),
    RoomPreset(key: "office", en: "Office", ru: "Кабинет"),
    RoomPreset(key: "balcony", en: "Balcony", ru: "Балкон"),
    RoomPreset(key: "bathroom", en: "Bathroom", ru: "Ванная"),
    RoomPreset(key: "other", en: "Other", ru: "Другое"),
  ]

  /// The rooms to offer: those already in the garden first, then the presets not yet used
  /// (compared without case).
  static func choices(existing: [String], russian: Bool) -> [String] {
    var seen = Set<String>()
    var result = [String]()
    let named = existing.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    for name in named + all.map({ $0.label(ru: russian) }) {
      if seen.insert(name.lowercased()).inserted { result.append(name) }
    }
    return result
  }
}
