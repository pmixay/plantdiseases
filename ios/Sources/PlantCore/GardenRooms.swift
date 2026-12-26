import Foundation

// The Garden tab's rooms, the plant journal, the cover photo and the photo lists of the plant
// screen, following Android's RoomRepository, PlantRepository and the plant detail
// controllers. A room is a name: a plant is in it when its `room` text matches the name
// without case, and a room the owner created stays in `Garden.rooms` while it is empty.

/// A room the owner created (Android RoomEntity). Its plants are found by name.
struct GardenRoom: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var created: Date?
}

/// One entry of a plant's journal (Android PlantJournalEntity). `type` is Android's journal
/// type string; an unknown one reads as a note, as on Android.
struct PlantJournalEntry: Codable, Identifiable, Equatable {
  var id = UUID()
  var type: String
  var text: String?
  var date = Date()

  var kind: PlantJournalKind { PlantJournalKind(rawValue: type) ?? .note }
}

/// Android's PlantRepository.JournalType.
enum PlantJournalKind: String, CaseIterable {
  case note, photo, watering, fertilising, repotting, pruning, misting

  /// A note needs text; the care logs may be saved empty (Android allowEmpty).
  var needsText: Bool { self == .note }
}

/// What the room card and the room screen show for one room, or for the unassigned plants.
struct GardenRoomSummary: Identifiable, Equatable {
  /// Nil for the unassigned bucket.
  var name: String?
  /// The plants of the room, newest first (Android orders plants by creation, newest first).
  var plantIDs: [UUID]
  /// Up to three photo file names (cover, else the latest scan) for the card's strip.
  var thumbnails: [String]
  var id: String { name.map { "room:" + GardenRooms.key($0) } ?? "unassigned" }
  var isUnassigned: Bool { name == nil }
}

enum GardenRooms {
  /// Longest room name (RoomDialogs NAME_MAX_LENGTH).
  static let nameLimit = 120
  /// Room card photo strip (RoomRepository THUMBNAIL_LIMIT).
  static let thumbnailLimit = 3

  /// Room names compare without case or surrounding space (Unicode aware, as Android's
  /// `equals(ignoreCase = true)`).
  static func key(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).folding(
      options: [.caseInsensitive], locale: nil)
  }

  /// The outcome of adding or renaming a room (RoomRepository.RoomNameResult).
  enum NameResult: Equatable {
    case success(String)
    case blank
    case taken
    case notFound
  }

  /// Text containment without case, as Android's `contains(query, ignoreCase = true)`.
  static func contains(_ text: String, _ query: String) -> Bool {
    query.isEmpty || text.range(of: query, options: [.caseInsensitive]) != nil
  }
}

extension Garden {
  // MARK: Rooms

  /// Every room by name: the rooms the owner created and the room names plants carry, one
  /// entry per name (the created spelling wins), sorted by name as Android's room list.
  var roomNames: [String] {
    var seen = [String: String]()
    for room in rooms ?? [] {
      let name = room.name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !name.isEmpty && seen[GardenRooms.key(name)] == nil { seen[GardenRooms.key(name)] = name }
    }
    for plant in plants {
      let name = plant.room.trimmingCharacters(in: .whitespacesAndNewlines)
      if !name.isEmpty && seen[GardenRooms.key(name)] == nil { seen[GardenRooms.key(name)] = name }
    }
    return seen.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  /// The room's name as the garden spells it, nil when no room has that name.
  func room(named name: String) -> String? {
    let key = GardenRooms.key(name)
    return roomNames.first { GardenRooms.key($0) == key }
  }

  /// The plants of a room (nil: the unassigned ones), newest first. Plants without a
  /// creation date count as oldest and keep their saved order among themselves.
  func plants(inRoom name: String?) -> [Plant] {
    let key = name.map(GardenRooms.key) ?? ""
    let here = plants.enumerated().filter { GardenRooms.key($0.element.room) == key }
    return here.sorted { a, b in
      let first = a.element.created ?? .distantPast
      let second = b.element.created ?? .distantPast
      if first != second { return first > second }
      return a.offset > b.offset
    }.map(\.element)
  }

  /// The photo a plant is shown with: its cover, else its latest scan.
  func photoName(of plantID: UUID) -> String? {
    if let cover = plant(plantID)?.cover, !cover.isEmpty { return cover }
    return scans(of: plantID).first?.filename
  }

  func summary(ofRoom name: String?) -> GardenRoomSummary {
    let here = plants(inRoom: name)
    let thumbs = here.lazy.compactMap { photoName(of: $0.id) }.prefix(GardenRooms.thumbnailLimit)
    return GardenRoomSummary(name: name, plantIDs: here.map(\.id), thumbnails: Array(thumbs))
  }

  /// The cards of the Garden tab for a search (GardenFragment.renderRoomsPane): the rooms whose
  /// name or one of whose plants' names contains the query, then the unassigned bucket when
  /// it has plants and, with a query, one of them matches.
  func roomCards(matching query: String) -> [GardenRoomSummary] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var cards = roomNames.map { summary(ofRoom: $0) }.filter { card in
      guard let name = card.name else { return false }
      if GardenRooms.contains(name, needle) { return true }
      return card.plantIDs.contains { id in GardenRooms.contains(plant(id)?.name ?? "", needle) }
    }
    let unassigned = summary(ofRoom: nil)
    let matches = unassigned.plantIDs.contains { id in
      GardenRooms.contains(plant(id)?.name ?? "", needle)
    }
    if !unassigned.plantIDs.isEmpty && matches { cards.append(unassigned) }
    return cards
  }

  /// Creates an empty room (RoomRepository.createRoom).
  mutating func addRoom(_ name: String, now: Date = Date()) -> GardenRooms.NameResult {
    let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(GardenRooms.nameLimit))
    if trimmed.isEmpty { return .blank }
    if room(named: trimmed) != nil { return .taken }
    var list = rooms ?? []
    list.append(GardenRoom(name: trimmed, created: now))
    rooms = list
    return .success(trimmed)
  }

  /// Renames a room and moves its plants with it (RoomRepository.renameRoom). Changing only
  /// the case of the name is allowed.
  mutating func renameRoom(_ old: String, to name: String) -> GardenRooms.NameResult {
    let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(GardenRooms.nameLimit))
    if trimmed.isEmpty { return .blank }
    let oldKey = GardenRooms.key(old)
    guard room(named: old) != nil else { return .notFound }
    if let clash = room(named: trimmed), GardenRooms.key(clash) != oldKey { return .taken }
    var list = (rooms ?? []).filter { GardenRooms.key($0.name) != oldKey }
    let created = (rooms ?? []).first { GardenRooms.key($0.name) == oldKey }
    list.append(GardenRoom(id: created?.id ?? UUID(), name: trimmed, created: created?.created))
    rooms = list
    for i in plants.indices where GardenRooms.key(plants[i].room) == oldKey {
      plants[i].room = trimmed
    }
    return .success(trimmed)
  }

  /// Deletes a room. Its plants stay and become unassigned (RoomRepository.deleteRoom).
  mutating func deleteRoom(_ name: String) {
    let key = GardenRooms.key(name)
    rooms = (rooms ?? []).filter { GardenRooms.key($0.name) != key }
    for i in plants.indices where GardenRooms.key(plants[i].room) == key { plants[i].room = "" }
  }

  // MARK: Journal

  /// Adds an entry at the top of the journal. Empty text is stored as none.
  mutating func addJournal(
    _ kind: PlantJournalKind, text: String?, to plantID: UUID, at date: Date = Date()
  ) {
    guard let i = plants.firstIndex(where: { $0.id == plantID }) else { return }
    let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    let entry = PlantJournalEntry(
      type: kind.rawValue, text: (clean?.isEmpty ?? true) ? nil : clean, date: date)
    plants[i].journal = [entry] + (plants[i].journal ?? [])
  }

  mutating func updateJournal(_ entryID: UUID, of plantID: UUID, text: String?) {
    guard let i = plants.firstIndex(where: { $0.id == plantID }),
      let j = plants[i].journal?.firstIndex(where: { $0.id == entryID })
    else { return }
    let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    plants[i].journal?[j].text = (clean?.isEmpty ?? true) ? nil : clean
  }

  mutating func deleteJournal(_ entryID: UUID, of plantID: UUID) {
    guard let i = plants.firstIndex(where: { $0.id == plantID }) else { return }
    plants[i].journal?.removeAll { $0.id == entryID }
  }

  /// The journal, newest first.
  func journal(of plantID: UUID) -> [PlantJournalEntry] {
    (plant(plantID)?.journal ?? []).sorted { $0.date > $1.date }
  }

  // MARK: Photos

  mutating func setCover(_ file: String?, of plantID: UUID) {
    guard let i = plants.firstIndex(where: { $0.id == plantID }) else { return }
    plants[i].cover = file
  }

  /// The scans the plant screen shows: readings only (an abstained or offline result never
  /// reaches the timeline, the health card or the gallery), newest first.
  func acceptedScans(of plantID: UUID) -> [Scan] {
    scans(of: plantID).filter { $0.result.canAssign }
  }

  /// The gallery of a plant (DetailPhotosController): every accepted scan photo, oldest
  /// first.
  func galleryPhotos(of plantID: UUID) -> [String] {
    var seen = Set<String>()
    return acceptedScans(of: plantID).reversed().map(\.filename).filter { seen.insert($0).inserted }
  }

  /// The photos the header opens (openHeroPhotoViewer): the cover first, then the scans
  /// oldest first, without repeats.
  func heroPhotos(of plantID: UUID) -> [String] {
    var seen = Set<String>()
    let cover = plant(plantID)?.cover.map { [$0] } ?? []
    let shots = acceptedScans(of: plantID).reversed().map(\.filename)
    return (cover + shots).filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}

/// Small rules of the plant screen that have no other home.
enum PlantDetailRules {
  /// Whole days since `date` (ImageUtils.formatRelativeDate): 0 is today, 1 yesterday.
  static func daysAgo(_ date: Date, now: Date = Date()) -> Int {
    Int(now.timeIntervalSince(date) / 86_400)
  }

  /// The class of the guide link (DetailExtraCardsController.guideIdForClass): only
  /// classes the guide has an article for; the legacy leaf spot keys read as leaf spot.
  static func guideClass(_ key: String?) -> String? {
    switch key {
    case "powdery_mildew", "gray_mold_botrytis", "viral_disease", "nutrient_deficiency",
      "leaf_scorch_underwatering":
      return key
    case "leaf_spot", "leaf_spot_fungal", "bacterial_leaf_spot": return "leaf_spot"
    default: return nil
    }
  }

  /// The scan history the progression request sends (ScanRepository.scanToProgressionPayload):
  /// the twelve newest accepted scans, oldest first.
  static func progressionHistory(_ scans: [Scan]) -> [[String: Any]] {
    let ordered = scans.filter { $0.result.canAssign }.sorted { $0.date < $1.date }.suffix(12)
    return ordered.map { scan in
      let result = scan.result
      var row: [String: Any] = [
        "class_name": result.class_name ?? "",
        "disease_name": result.disease_name ?? "",
        "confidence": Double(result.confidence ?? 0),
        "is_healthy": result.is_healthy ?? (result.class_name == "healthy"),
        "warnings": result.warnings ?? [],
        "abstained": false,
      ]
      if let severity = result.severity { row["severity"] = severity }
      return row
    }
  }

  /// The care plan's watering interval and feeding interval in days, applied to a plant as
  /// its schedule ("Use as reminder defaults"). Nil fields leave the plant as it is.
  static func scheduleDefaults(wateringDays: Int?, fertiliseWeeks: Int?) -> (water: Int?, feed: Int?) {
    let water = wateringDays.flatMap { $0 > 0 ? min(180, $0) : nil }
    let feed = fertiliseWeeks.flatMap { $0 > 0 ? min(90, $0 * 7) : nil }
    return (water, feed)
  }
}

/// The answer of POST /api/progression the plant screen reads.
struct PlantProgression: Decodable, Equatable {
  var trend: String?
  var sparkline: [Double]?
  var history_length: Int?
  var alert: Bool?
}

// MARK: Cure plan and treatment start

/// CarePlanCardView.lightTierLabel: the light tier of a care plan. Anything the app does not
/// know reads as bright indirect light.
enum PlantLightTier: Equatable {
  case low, medium, direct, bright

  init(_ tier: String?) {
    switch tier {
    case "low_light", "low": self = .low
    case "medium_light", "medium": self = .medium
    case "direct_sun", "direct": self = .direct
    default: self = .bright
    }
  }
}

extension PlantDetailRules {
  /// The treatment the scan itself carried (storedTreatment): the language asked for first,
  /// the other one when that is empty.
  static func storedTreatment(_ result: Diagnosis, russian: Bool) -> [String] {
    let first = (russian ? result.treatment_ru : result.treatment) ?? []
    let clean = first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    if !clean.isEmpty { return clean }
    let other = (russian ? result.treatment : result.treatment_ru) ?? []
    return other.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  }

  /// Whether a scan diagnosed a disease (isHealthyVerdict and isAbstainedScan are false).
  static func diagnosesDisease(_ result: Diagnosis) -> Bool {
    guard result.canAssign, let key = result.class_name, !key.isEmpty else { return false }
    if result.is_healthy == true || key == "healthy" || key == "not_a_plant" { return false }
    return true
  }

  /// The treatment course a cure plan starts (CareRepository.ensureTreatmentPlanForScan):
  /// the served actions, or the scan's own when the server sent none, three days apart, and
  /// the served checkpoints.
  static func treatment(
    served: ScanCarePlan?, stored: [String], source: UUID, started: Date = Date(),
    calendar: Calendar = .current
  ) -> Treatment? {
    let actions = (served?.treatment ?? []).filter {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    let checkpoints = (served?.checkpoints ?? []).compactMap { point -> Plan.Checkpoint? in
      guard let day = point.day, let check = point.check else { return nil }
      return Plan.Checkpoint(day: day, check: check)
    }
    let plan = Plan(
      checkpoints: checkpoints, key_action: served?.key_action, light_tier: served?.light_tier,
      humidity_target: served?.humidity_target, treatment: actions.isEmpty ? stored : actions,
      follow_up_days: served?.follow_up_days, watering_days: nil)
    return Treatment(plan, source: source, started: started, calendar: calendar)
  }
}

extension Garden {
  /// The newest scan that is a reading (accepted, not abstained): the cure plan's source.
  func latestReading(of plantID: UUID) -> Scan? { acceptedScans(of: plantID).first }

  /// maybeStartTreatmentPlan's three guards: the scan diagnosed a disease, it is still the
  /// plant's newest scan, no course was ever started from it, and an open course for the
  /// same disease is kept rather than restarted.
  func shouldStartTreatment(for plantID: UUID, from scan: Scan) -> Bool {
    guard PlantDetailRules.diagnosesDisease(scan.result),
      scans(of: plantID).first?.id == scan.id, let plant = plant(plantID)
    else { return false }
    guard let course = plant.treatment else { return true }
    if course.source == scan.id { return false }
    if course.active,
      let earlier = scans.first(where: { $0.id == course.source }),
      earlier.result.class_name == scan.result.class_name
    {
      return false
    }
    return true
  }

  /// Starts `course` on the plant when the guards still hold (the garden may have changed
  /// while the care plan loaded).
  mutating func startTreatment(_ course: Treatment, for plantID: UUID, from scan: Scan) -> Bool {
    guard shouldStartTreatment(for: plantID, from: scan),
      let i = plants.firstIndex(where: { $0.id == plantID })
    else { return false }
    plants[i].treatment = course
    return true
  }

  /// The header's "Waterings" count: watering entries of the journal.
  func wateringCount(of plantID: UUID) -> Int {
    (plant(plantID)?.journal ?? []).filter { $0.kind == .watering }.count
  }
}
