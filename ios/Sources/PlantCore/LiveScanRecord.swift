import Foundation

/// What a saved live scan needs to rebuild its pages: the submitted leaves in order, each with
/// its target box and the server's answer (Android's `LiveScanRecord`).
struct LiveScanRecord: Codable {
  static let currentVersion = 1
  var version = Self.currentVersion
  let leaves: [LiveScanLeaf]

  init(leaves: [LiveScanLeaf]) { self.leaves = leaves }

  /// Nil for damaged JSON or a version this build cannot read.
  static func read(_ data: Data) -> LiveScanRecord? {
    guard let record = try? JSONDecoder().decode(Self.self, from: data),
      record.version == currentVersion
    else { return nil }
    return record
  }
}

struct LiveScanLeaf: Codable {
  let id: Int
  // The target leaf in its photo, as fractions of width and height.
  let left: Float
  let top: Float
  let right: Float
  let bottom: Float
  /// The review accepted `response` for this leaf.
  let confirmed: Bool
  let response: Diagnosis?
  /// Where the leaf sits on the plant: 0 upper, 1 middle, 2 lower. Nil when the pass could not
  /// tell.
  let band: Int?
  /// The same leaf from another angle, when the pass had room for a second photo.
  let second: LiveLeafView?

  var box: Box { Box(left: left, top: top, right: right, bottom: bottom) }

  init(
    id: Int, box: Box, response: Diagnosis?, confirmed: Bool, band: Int? = nil,
    second: LiveLeafView? = nil
  ) {
    self.id = id
    left = box.left
    top = box.top
    right = box.right
    bottom = box.bottom
    self.confirmed = confirmed
    self.response = response?.shown
    self.band = band
    self.second = second
  }
}

/// A second photo of a leaf: its own box and its own answer.
struct LiveLeafView: Codable {
  let left: Float
  let top: Float
  let right: Float
  let bottom: Float
  let confirmed: Bool
  let response: Diagnosis?

  var box: Box { Box(left: left, top: top, right: right, bottom: bottom) }

  init(box: Box, response: Diagnosis?, confirmed: Bool) {
    left = box.left
    top = box.top
    right = box.right
    bottom = box.bottom
    self.confirmed = confirmed
    self.response = response?.shown
  }
}

extension Diagnosis {
  /// Only what the pages show: no feedback receipt and no community capability.
  fileprivate var shown: Diagnosis {
    var copy = self
    copy.scan_id = nil
    copy.feedback_receipt = nil
    return copy
  }
}

/// A saved live scan as a list shows it: the plant's result and the counts, without the leaves.
struct LiveScanCard: Codable, Equatable, Identifiable {
  let passID: UUID
  let date: Date
  var species: LiveSpecies?
  /// The class of the plant's result, or nil when the photos settled nothing.
  let classKey: String?
  let diseaseName: String
  let diseaseNameRu: String
  let checked: Int
  let healthy: Int
  let unresolved: Int
  /// Leaves with the leading disease.
  let affected: Int
  let diseaseCount: Int
  let uncertain: Bool
  /// The garden plant that the scan belongs to.
  var plant: UUID?

  var id: UUID { passID }
  var isDiseased: Bool { diseaseCount > 0 }
  /// A certain healthy result. An uncertain one is neither healthy nor sick in a list.
  var isHealthy: Bool { classKey != nil && !isDiseased && !uncertain }
}

/// One finished live scan: its card and its leaves.
struct LiveScan {
  var card: LiveScanCard
  let record: LiveScanRecord

  init(card: LiveScanCard, record: LiveScanRecord) {
    self.card = card
    self.record = record
  }

  init(
    passID: UUID, leaves: [LiveScanLeaf], species: LiveSpecies?, date: Date, plant: UUID? = nil
  ) {
    let combined = LiveVerdict(leaves.map { LiveLeafRow($0) })
    // Uncertain diseases beside a healthy verdict stay on the page, off the list card.
    let sick = combined.main.map { $0.is_healthy != true } ?? false
    let diseases = sick ? combined.diseases : []
    record = LiveScanRecord(leaves: leaves)
    card = LiveScanCard(
      passID: passID, date: date, species: species, classKey: combined.main?.class_name,
      diseaseName: combined.main?.disease_name ?? "",
      diseaseNameRu: combined.main?.disease_name_ru ?? "", checked: combined.checked,
      healthy: combined.healthy, unresolved: combined.unresolved,
      affected: diseases.first?.count ?? 0, diseaseCount: diseases.count,
      uncertain: combined.uncertain, plant: plant)
  }
}

/// Finished live scans on this phone (Android's `LiveScanStore`): one private folder per pass
/// with the photos, the leaves, the card and an image-free report. Nothing here uploads
/// anything. The garden's health and streaks read photo scans only, so a live scan stays out of
/// `garden.json`: its card holds the link to its plant.
@MainActor
final class LiveScanStore {
  /// The folder of the store, beside the photo scans.
  nonisolated static let folderName = "live_scans"
  private nonisolated static let cardName = "card.json"
  private nonisolated static let recordName = "leaves.json"

  nonisolated let root: URL
  private let writing: Data.WritingOptions
  private let plantExists: (UUID) -> Bool
  /// Newest first.
  private(set) var cards = [LiveScanCard]() {
    didSet { if cards != oldValue { onChange?() } }
  }
  var onChange: (() -> Void)?

  /// The app adds file protection to `writing`.
  init(
    root: URL, writing: Data.WritingOptions = .atomic, plantExists: @escaping (UUID) -> Bool
  ) {
    self.root = root
    self.writing = writing
    self.plantExists = plantExists
  }

  /// Reads the cards, and removes what a killed app left behind: a folder gets its name only
  /// after everything in it is written.
  func load() {
    let files = FileManager.default
    var found = [LiveScanCard]()
    for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] {
      let folder = root.appendingPathComponent(name, isDirectory: true)
      let file = folder.appendingPathComponent(Self.cardName)
      guard let id = UUID(uuidString: name), files.fileExists(atPath: file.path) else {
        try? files.removeItem(at: folder)
        continue
      }
      if let data = try? Data(contentsOf: file),
        let card = try? JSONDecoder().decode(LiveScanCard.self, from: data), card.passID == id
      {
        found.append(card)
      }
    }
    cards = Self.sorted(found)
  }

  func card(_ passID: UUID) -> LiveScanCard? { cards.first { $0.passID == passID } }

  /// The live scans of one garden plant, newest first.
  func scans(of plant: UUID) -> [LiveScanCard] { cards.filter { $0.plant == plant } }

  /// Writes a finished pass. A failure leaves nothing behind. True when the pass is saved, also
  /// if it already was. A plant deleted while the photos were written is no reason to lose them.
  func save(
    _ scan: LiveScan, overview: Data?, photos: [LivePhoto], secondPhotos: [LivePhoto?] = [],
    report: Data? = nil
  ) async -> Bool {
    let id = scan.card.passID
    if card(id) != nil { return true }
    var contents = [(name: String, data: Data)]()
    if let overview { contents.append((Self.overviewName, overview)) }
    for (index, photo) in photos.enumerated() {
      guard let data = photo() else { return false }
      contents.append((Self.leafName(index), data))
    }
    for (index, photo) in secondPhotos.enumerated() {
      if let data = photo?() { contents.append((Self.secondName(index), data)) }
    }
    if let report { contents.append((Self.reportName, report)) }
    guard let record = try? JSONEncoder().encode(scan.record) else { return false }
    contents.append((Self.recordName, record))

    let staging = root.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: true)
    let options = writing
    let files = contents
    defer { try? FileManager.default.removeItem(at: staging) }
    do {
      try await Task.detached {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for file in files {
          try file.data.write(to: staging.appendingPathComponent(file.name), options: options)
        }
      }.value
      if card(id) != nil { return true }
      var card = scan.card
      if let plant = card.plant, !plantExists(plant) { card.plant = nil }
      try JSONEncoder().encode(card).write(
        to: staging.appendingPathComponent(Self.cardName), options: options)
      let folder = folder(id)
      try? FileManager.default.removeItem(at: folder)
      try FileManager.default.moveItem(at: staging, to: folder)
      cards = Self.sorted(cards + [card])
      return true
    } catch {
      return false
    }
  }

  /// Puts a saved scan on a garden plant, or takes it off with nil. False when the scan or the
  /// plant is gone.
  @discardableResult
  func attach(_ passID: UUID, to plant: UUID?) -> Bool {
    if let plant, !plantExists(plant) { return false }
    return change(passID) { $0.plant = plant }
  }

  /// Names the plant of a scan saved before its species was known. A scan deleted in the
  /// meantime stays deleted.
  func setSpecies(_ passID: UUID, _ species: LiveSpecies) {
    change(passID) { $0.species = species }
  }

  /// The plant left the garden. Its live scans stay in the history.
  func plantRemoved(_ plant: UUID) {
    for card in scans(of: plant) { change(card.passID) { $0.plant = nil } }
  }

  /// The card goes first: a folder left behind by a failure is swept by `load`.
  func delete(_ passID: UUID) {
    cards.removeAll { $0.passID == passID }
    try? FileManager.default.removeItem(
      at: folder(passID).appendingPathComponent(Self.cardName))
    try? FileManager.default.removeItem(at: folder(passID))
  }

  func clear() {
    cards = []
    try? FileManager.default.removeItem(at: root)
  }

  /// A saved scan with its leaves. Nil when this build cannot read it.
  func scan(_ passID: UUID) -> LiveScan? {
    guard let card = card(passID),
      let data = try? Data(contentsOf: folder(passID).appendingPathComponent(Self.recordName)),
      let record = LiveScanRecord.read(data)
    else { return nil }
    return LiveScan(card: card, record: record)
  }

  /// The plant's latest live scan before `date`, to compare a newer one with.
  func previous(of plant: UUID, before date: Date) -> LiveScan? {
    scans(of: plant).first { $0.date < date }.flatMap { scan($0.passID) }
  }

  /// The result pages of a saved scan. The photos are read when a page asks for them.
  func result(_ passID: UUID) -> LiveResultData? {
    guard let scan = scan(passID) else { return nil }
    let leaves = scan.record.leaves
    return LiveResultData(
      leaves: leaves,
      photos: leaves.indices.map { index in Self.photo(leafPhoto(passID, index)) },
      secondPhotos: leaves.indices.map { index in
        leaves[index].second == nil ? nil : Self.photo(secondPhoto(passID, index))
      }, species: scan.card.species)
  }

  /// The wide photo, or the first leaf of a scan without one.
  nonisolated func cover(_ card: LiveScanCard) -> URL {
    let wide = overviewPhoto(card.passID)
    let exists = FileManager.default.fileExists(atPath: wide.path)
    return exists || card.checked == 0 ? wide : leafPhoto(card.passID, 0)
  }

  nonisolated func overviewPhoto(_ passID: UUID) -> URL {
    folder(passID).appendingPathComponent(Self.overviewName)
  }

  nonisolated func leafPhoto(_ passID: UUID, _ index: Int) -> URL {
    folder(passID).appendingPathComponent(Self.leafName(index))
  }

  /// The second photo of a leaf. Only a leaf with a second view in its record has one.
  nonisolated func secondPhoto(_ passID: UUID, _ index: Int) -> URL {
    folder(passID).appendingPathComponent(Self.secondName(index))
  }

  /// The scan's image-free performance report, for sharing.
  nonisolated func report(_ passID: UUID) -> URL {
    folder(passID).appendingPathComponent(Self.reportName)
  }

  @discardableResult
  private func change(_ passID: UUID, _ edit: (inout LiveScanCard) -> Void) -> Bool {
    guard let index = cards.firstIndex(where: { $0.passID == passID }) else { return false }
    var card = cards[index]
    edit(&card)
    do {
      try JSONEncoder().encode(card).write(
        to: folder(passID).appendingPathComponent(Self.cardName), options: writing)
    } catch {
      return false
    }
    cards[index] = card
    return true
  }

  private nonisolated func folder(_ passID: UUID) -> URL {
    root.appendingPathComponent(passID.uuidString.lowercased(), isDirectory: true)
  }

  private nonisolated static let overviewName = "overview.jpg"
  private nonisolated static let reportName = "report.json"
  private nonisolated static func leafName(_ index: Int) -> String { "leaf_\(index).jpg" }
  private nonisolated static func secondName(_ index: Int) -> String { "leaf_\(index)_second.jpg" }

  private nonisolated static func photo(_ url: URL) -> LivePhoto { { try? Data(contentsOf: url) } }

  private static func sorted(_ cards: [LiveScanCard]) -> [LiveScanCard] {
    cards.sorted {
      $0.date != $1.date ? $0.date > $1.date : $0.passID.uuidString < $1.passID.uuidString
    }
  }
}
