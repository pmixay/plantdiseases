import Foundation

struct LeafCard: Identifiable, Codable {
  let id: UUID
  let date: Date
  let verdict: Diagnosis?
  let certain: Bool
  let checked, share: Int
  let thumbnails: [Data]
  /// The garden plant this scan belongs to. A plant that is gone counts as none.
  var plant: UUID?

  init(_ record: LeafRecord, thumbnails: [Data]) {
    id = record.id
    date = record.date
    let summary = record.summary
    verdict = summary.main?.answer
    certain = summary.main?.certain == true
    checked = summary.checked
    share = summary.share
    plant = record.plant
    self.thumbnails = thumbnails
  }
}

enum HistoryScan: Identifiable {
  case photo(Scan)
  case live(LeafCard)

  var id: UUID {
    switch self { case .photo(let scan): return scan.id; case .live(let card): return card.id }
  }
  var date: Date {
    switch self { case .photo(let scan): return scan.date; case .live(let card): return card.date }
  }

  static func list(_ photos: [Scan], _ live: [LeafCard], filter: MyScansModel.Filter) -> [Self] {
    let ordinary = MyScansModel.filtered(MyScansModel.listed(photos), filter).map(Self.photo)
    let cards = live.filter { card in
      switch filter {
      case .all: return true
      // An uncertain finding is neither.
      case .healthy: return card.certain && card.verdict?.is_healthy == true
      case .diseased: return card.certain && card.verdict?.is_healthy == false
      }
    }
    return (ordinary + cards.map(Self.live)).sorted { $0.date > $1.date }
  }
}

/// One atomic directory per pass. Listing reads only the small card files and
/// opening a result never constructs a submission or touches the network.
actor LeafArchive {
  private let root: URL
  private let files = FileManager.default
  private let encoder = PropertyListEncoder()
  private let decoder = PropertyListDecoder()
  private struct Pending: Codable {
    let id: UUID
    let owner: String
    var attempts = 0
  }
  private var sending = Set<UUID>()
  private var queue: URL { root.appendingPathComponent("pending-reports") }

  private func pending() throws -> [Pending] {
    guard files.fileExists(atPath: queue.path) else { return [] }
    return try decoder.decode([Pending].self, from: Data(contentsOf: queue))
  }

  private func store(_ list: [Pending]) throws {
    try encoder.encode(Array(list.suffix(32))).write(to: queue, options: options)
  }

  func enqueue(_ id: UUID, owner: String) throws -> Bool {
    let marker = folder(id).appendingPathComponent("report-queued")
    guard files.fileExists(atPath: folder(id).path), !files.fileExists(atPath: marker.path) else { return false }
    let list = try pending()
    guard !list.contains(where: { $0.id == id }) else { return false }
    try store(list + [Pending(id: id, owner: owner)])
    try Data().write(to: marker, options: options)
    return true
  }

  func reports(for owner: String) throws -> [UUID] {
    try pending().filter { $0.owner == owner && !sending.contains($0.id) }.map(\.id)
  }

  /// Count before the request so even a process exit cannot reset the limit.
  func claim(_ id: UUID, owner: String) throws -> Bool {
    var list = try pending()
    guard !sending.contains(id), let i = list.firstIndex(where: { $0.id == id && $0.owner == owner }) else { return false }
    if list[i].attempts >= 8 || !files.fileExists(atPath: folder(id).path) {
      list.remove(at: i)
      try store(list)
      return false
    }
    list[i].attempts += 1
    try store(list)
    sending.insert(id)
    return true
  }

  func report(_ id: UUID) throws -> Data {
    struct Measurements: Decodable { let metrics: LeafMetrics }
    let data = try Data(contentsOf: folder(id).appendingPathComponent("result-v1"), options: .mappedIfSafe)
    return try decoder.decode(Measurements.self, from: data).metrics.json()
  }

  func finishReport(_ id: UUID, retry: Bool) {
    sending.remove(id)
    guard let list = try? pending(), let item = list.first(where: { $0.id == id }) else { return }
    if !retry || item.attempts >= 8 { try? store(list.filter { $0.id != id }) }
  }

  init(root: URL) {
    self.root = root.appendingPathComponent("live-scans", isDirectory: true)
    encoder.outputFormat = .binary
  }

  private var options: Data.WritingOptions {
    #if os(iOS)
    return [.atomic, .completeFileProtection]
    #else
    return .atomic
    #endif
  }

  private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

  func save(_ record: LeafRecord, thumbnails: [Data]) throws {
    guard record.photos.count == record.results.count, (1...8).contains(record.photos.count),
      record.photos.allSatisfy(\.usable), record.results.contains(where: { (try? $0.validated()) != nil })
    else { throw APIError.invalid }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    #if os(iOS) || os(macOS)
    var directory = root
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try directory.setResourceValues(attributes)
    #endif
    let temp = root.appendingPathComponent(".stage-" + UUID().uuidString)
    try files.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: temp) }
    try encoder.encode(record).write(to: temp.appendingPathComponent("result-v1"), options: options)
    try encoder.encode(LeafCard(record, thumbnails: thumbnails))
      .write(to: temp.appendingPathComponent("card-v1"), options: options)
    try Task.checkCancellation()
    try files.moveItem(at: temp, to: folder(record.id))
  }

  /// Species is absent from the card. Replace only the full record, preserving
  /// its date, evidence and ID. Never recreate a result deleted during lookup.
  func replaceSpecies(_ id: UUID, species: String, common: String?) throws {
    var record = try open(id)
    record.species = species
    record.common = common
    try encoder.encode(record).write(to: folder(id).appendingPathComponent("result-v1"), options: options)
  }

  /// Links a scan to a garden plant. The card holds the link: the photos stay untouched.
  func attach(_ id: UUID, to plant: UUID?) throws {
    var card = try card(id)
    card.plant = plant
    try encoder.encode(card).write(to: folder(id).appendingPathComponent("card-v1"), options: options)
  }

  /// A deleted plant leaves its scans behind.
  func detach(_ plant: UUID) throws {
    for card in try list() where card.plant == plant { try attach(card.id, to: nil) }
  }

  /// The live scan of the same plant before this one.
  func previous(_ record: LeafRecord) throws -> LeafRecord? {
    guard let plant = record.plant else { return nil }
    return try list().first { $0.plant == plant && $0.id != record.id && $0.date < record.date }.map { try open($0.id) }
  }

  private func card(_ id: UUID) throws -> LeafCard {
    let card = try decoder.decode(LeafCard.self, from: Data(contentsOf: folder(id).appendingPathComponent("card-v1")))
    guard card.id == id else { throw APIError.invalid }
    return card
  }

  func list() throws -> [LeafCard] {
    guard files.fileExists(atPath: root.path) else { return [] }
    var cards = [LeafCard]()
    for name in try files.contentsOfDirectory(atPath: root.path) {
      if name.hasPrefix(".stage-") { try? files.removeItem(at: root.appendingPathComponent(name)) }
      guard let id = UUID(uuidString: name) else { continue }
      cards.append(try card(id))
    }
    return cards.sorted { $0.date > $1.date }
  }

  func open(_ id: UUID) throws -> LeafRecord {
    let data = try Data(contentsOf: folder(id).appendingPathComponent("result-v1"))
    var record = try decoder.decode(LeafRecord.self, from: data)
    guard record.id == id, (1...8).contains(record.photos.count),
      record.results.count == record.photos.count else { throw APIError.invalid }
    record.plant = try card(id).plant
    return record
  }

  func delete(_ id: UUID) throws {
    try files.removeItem(at: folder(id))
    finishReport(id, retry: false)
  }
  func clear() throws {
    sending.removeAll()
    if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
  }
}
