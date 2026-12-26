import Foundation

struct Scan: Identifiable, Codable {
  var id = UUID()
  var date = Date()
  var plantID: UUID?
  let result: Diagnosis
  var filename: String { id.uuidString + ".jpg" }
}

// Saved data: garden.json on phones that already hold plants must keep decoding. Every field
// added after the first release is optional (synthesized Codable needs Optional for a key that
// may be missing), and `GardenModelTests` decodes a file of the original shape.
struct Plant: Identifiable, Codable {
  var id = UUID()
  var name: String
  var species = ""
  var room = ""
  var interval = 7
  var lastWatered = Date()
  var notes = ""
  var treatment: Treatment?
  var wateringReminder: Bool?
  // Added with the plant detail screen and the fuller care model.
  var scientificName: String?
  /// Days between feedings. Nil means feeding is not tracked for this plant.
  var fertilizeInterval: Int?
  var lastFed: Date?
  var feedingReminder: Bool?
  var reminders: [CareReminder]?
  /// Finished care actions, newest last, capped at `Garden.logLimit`.
  var log: [CareEvent]?
  var created: Date?
  // Added with the rebuilt garden (rooms, journal, gallery): optional for the same reason.
  /// The owner's own notes over time (Android's plant journal), newest first.
  var journal: [PlantJournalEntry]?
  /// File name, in the garden folder, of the photo the owner chose as the plant's cover.
  var cover: String?

  /// Missing times in older gardens mean 09:00.
  var wateringHour: Int?
  var wateringMinute: Int?
  var feedingHour: Int?
  var feedingMinute: Int?
  /// At most one deferred alert per job, persisted alongside its care anchor.
  var snoozes: [String: CareSnooze]?

  func nextWatering(in calendar: Calendar = .current) -> Date {
    calendar.date(byAdding: .day, value: interval, to: lastWatered) ?? lastWatered
  }

  // MARK: Feeding

  var feeds: Bool { (fertilizeInterval ?? 0) > 0 }
  /// Feeding counts from the last feeding, or from the last watering when none is recorded.
  var feedAnchor: Date { lastFed ?? lastWatered }

  func nextFeeding(in calendar: Calendar = .current) -> Date? {
    guard let days = fertilizeInterval, days > 0 else { return nil }
    return calendar.date(byAdding: .day, value: days, to: feedAnchor)
  }

  // MARK: Species category

  /// The lunar and feeding category, guessed from the species text (Android PlantCategory).
  var category: PlantCategory {
    PlantCategoryClassifier.classify(scientific: scientificName, common: species)
  }

  /// The text a species lookup should use: the Latin name when known.
  var speciesQuery: String {
    let latin = scientificName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return latin.isEmpty ? species.trimmingCharacters(in: .whitespacesAndNewlines) : latin
  }

  // MARK: Recurring care

  /// Every recurring job of this plant as projection input: watering always, feeding when an
  /// interval is set, then the enabled custom reminders. The calendar and notifications share times.
  func careJobs(russian: Bool = false) -> [CareQueue.Reminder] {
    var jobs = [
      CareQueue.Reminder(
        id: ReminderPresets.watering, plantID: id, type: ReminderPresets.watering,
        title: ReminderPresets.preset(forType: ReminderPresets.watering).label(ru: russian),
        intervalDays: interval, hour: wateringHour ?? 9, minute: wateringMinute ?? 0,
        enabled: interval > 0, anchor: lastWatered)
    ]
    if let days = fertilizeInterval, days > 0 {
      jobs.append(
        CareQueue.Reminder(
          id: ReminderPresets.fertilize, plantID: id, type: ReminderPresets.fertilize,
          title: ReminderPresets.preset(forType: ReminderPresets.fertilize).label(ru: russian),
          intervalDays: days, hour: feedingHour ?? 9, minute: feedingMinute ?? 0,
          enabled: true, anchor: feedAnchor))
    }
    for item in reminders ?? [] {
      jobs.append(
        CareQueue.Reminder(
          id: item.id.uuidString, plantID: id, type: item.type, title: item.title(russian: russian),
          intervalDays: item.interval, hour: item.hour, minute: item.minute,
          enabled: item.enabled, anchor: item.anchor))
    }
    return jobs
  }

  /// The finished actions, oldest first.
  var careLog: [CareEvent] { log ?? [] }

  func lastDone(_ item: String) -> Date? {
    careLog.last { $0.item == item }?.at
  }

  /// The soonest open job of this plant: its type, due moment and the whole days from today
  /// (negative when overdue).
  func nextCare(now: Date = Date(), calendar: Calendar = .current) -> NextCare? {
    let today = CareQueue.epochDay(of: now, calendar: calendar)
    var best: NextCare?
    for job in careJobs() where job.enabled {
      let due = CareQueue.dueAt(job, occurrence: 0, calendar: calendar)
      let item = NextCare(
        type: job.type, due: due, days: CareQueue.epochDay(of: due, calendar: calendar) - today,
        reminderID: job.id)
      if best == nil || item.due < best!.due { best = item }
    }
    return best
  }
}

/// The next open care job of a plant.
struct NextCare: Equatable {
  var type: String
  var due: Date
  /// Whole calendar days from today, negative when overdue, 0 for today.
  var days: Int
  var reminderID: String
  var overdue: Bool { days < 0 }
}

struct Garden: Codable {
  static let logLimit = 400

  var plants = [Plant]()
  var scans = [Scan]()
  /// Rooms the owner created, kept even while they hold no plant. A plant belongs to a room
  /// through its `room` text, compared without case (see GardenRooms.swift).
  var rooms: [GardenRoom]?
  func health(_ id: UUID, now: Date = Date()) -> Health {
    let treatment = plants.first { $0.id == id }?.treatment
    let due = treatment?.steps.filter { $0.date <= now } ?? []
    return Health(
      scans.compactMap { scan in
        guard scan.plantID == id, scan.result.canAssign, let score = scan.result.confidence else {
          return nil
        }
        return Health.Reading(
          date: scan.date, healthy: scan.result.is_healthy ?? (scan.result.class_name == "healthy"),
          confidence: score)
      }, now: now, active: treatment?.active == true, due: due.count, done: due.filter(\.done).count
    )
  }

  func plant(_ id: UUID) -> Plant? { plants.first { $0.id == id } }

  /// All scans of a plant, newest first.
  func scans(of plantID: UUID) -> [Scan] {
    scans.filter { $0.plantID == plantID }.sorted { $0.date > $1.date }
  }

  /// Scans that count as a reading of the plant (not a refusal).
  func readings(of plantID: UUID) -> [Scan] { scans(of: plantID).filter { $0.result.canAssign } }

  // MARK: Searching and grouping

  /// Plants whose name, species, Latin name or room contains `query` (case and diacritics
  /// ignored). An empty query matches all.
  func plants(matching query: String) -> [Plant] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return plants }
    return plants.filter { plant in
      [plant.name, plant.species, plant.scientificName ?? "", plant.room].contains {
        $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      }
    }
  }

  struct RoomGroup: Identifiable, Equatable {
    var room: String
    var plantIDs: [UUID]
    var id: String { room }
  }

  /// Plants grouped by room, rooms by name, the unassigned group last (as on Android). Room
  /// names are compared without case, so "kitchen" and "Kitchen " are one room; the first
  /// spelling seen is the one shown.
  static func groups(_ plants: [Plant]) -> [RoomGroup] {
    func key(_ room: String) -> String {
      room.trimmingCharacters(in: .whitespacesAndNewlines).folding(
        options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
    var names = [String: String]()
    for plant in plants {
      let trimmed = plant.room.trimmingCharacters(in: .whitespacesAndNewlines)
      if names[key(plant.room)] == nil { names[key(plant.room)] = trimmed }
    }
    let named = names.filter { !$0.key.isEmpty }.sorted {
      $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending
    }
    let keys = named.map(\.key) + (names[""] != nil ? [""] : [])
    return keys.map { k in
      RoomGroup(room: names[k] ?? "", plantIDs: plants.filter { key($0.room) == k }.map(\.id))
    }
  }

  // MARK: Care actions

  private mutating func note(_ item: String, plant index: Int, at date: Date) {
    plants[index].snoozes?[item] = nil
    var log = plants[index].log ?? []
    log.append(CareEvent(item: item, at: date))
    if log.count > Garden.logLimit { log.removeFirst(log.count - Garden.logLimit) }
    plants[index].log = log
  }

  /// Watering happened: the next one is a full interval later.
  mutating func markWatered(_ id: UUID, at date: Date = Date()) {
    guard let i = plants.firstIndex(where: { $0.id == id }) else { return }
    plants[i].lastWatered = date
    note(ReminderPresets.watering, plant: i, at: date)
  }

  mutating func markFed(_ id: UUID, at date: Date = Date()) {
    guard let i = plants.firstIndex(where: { $0.id == id }) else { return }
    plants[i].lastFed = date
    note(ReminderPresets.fertilize, plant: i, at: date)
  }

  /// A custom reminder was done: it counts again from now.
  mutating func markDone(reminder: UUID, of plantID: UUID, at date: Date = Date()) {
    guard let i = plants.firstIndex(where: { $0.id == plantID }),
      let j = plants[i].reminders?.firstIndex(where: { $0.id == reminder })
    else { return }
    plants[i].reminders?[j].anchor = date
    note(reminder.uuidString, plant: i, at: date)
  }

  /// Marks a job of a plant done by its `CareQueue.Reminder.id`.
  mutating func complete(job: String, of plantID: UUID, at date: Date = Date()) {
    switch job {
    case ReminderPresets.watering: markWatered(plantID, at: date)
    case ReminderPresets.fertilize: markFed(plantID, at: date)
    default:
      if let id = UUID(uuidString: job) { markDone(reminder: id, of: plantID, at: date) }
    }
  }

  /// Removes the plant and its care; its scans stay, unlinked (Android SET_NULL).
  mutating func removePlant(_ id: UUID) {
    plants.removeAll { $0.id == id }
    for i in scans.indices where scans[i].plantID == id { scans[i].plantID = nil }
  }
}
