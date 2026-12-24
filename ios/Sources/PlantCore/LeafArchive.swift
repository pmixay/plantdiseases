import Foundation

struct LeafCard: Identifiable, Codable {
  let id: UUID
  let date: Date
  let verdict: Diagnosis?
  let certain: Bool
  let checked, share: Int
  let thumbnails: [Data]

  init(_ record: LeafRecord, thumbnails: [Data]) {
    id = record.id
    date = record.date
    let summary = record.summary
    verdict = summary.main?.answer
    certain = summary.main?.certain == true
    checked = summary.checked
    share = summary.share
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
      case .healthy: return card.verdict?.is_healthy == true
      case .diseased: return card.verdict?.is_healthy == false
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
  init(root: URL) {
    self.root = root.appendingPathComponent("live-scans", isDirectory: true)
    encoder.outputFormat = .binary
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
    var options: Data.WritingOptions = [.atomic]
    #if os(iOS)
    options.insert(.completeFileProtection)
    #endif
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
    var options: Data.WritingOptions = [.atomic]
    #if os(iOS)
    options.insert(.completeFileProtection)
    #endif
    try encoder.encode(record).write(to: folder(id).appendingPathComponent("result-v1"), options: options)
  }

  func list() throws -> [LeafCard] {
    guard files.fileExists(atPath: root.path) else { return [] }
    var cards = [LeafCard]()
    for name in try files.contentsOfDirectory(atPath: root.path) {
      if name.hasPrefix(".stage-") { try? files.removeItem(at: root.appendingPathComponent(name)) }
      guard let id = UUID(uuidString: name) else { continue }
      let data = try Data(contentsOf: folder(id).appendingPathComponent("card-v1"))
      let card = try decoder.decode(LeafCard.self, from: data)
      guard card.id == id else { throw APIError.invalid }
      cards.append(card)
    }
    return cards.sorted { $0.date > $1.date }
  }

  func open(_ id: UUID) throws -> LeafRecord {
    let data = try Data(contentsOf: folder(id).appendingPathComponent("result-v1"))
    let record = try decoder.decode(LeafRecord.self, from: data)
    guard record.id == id, (1...8).contains(record.photos.count),
      record.results.count == record.photos.count else { throw APIError.invalid }
    return record
  }

  func delete(_ id: UUID) throws { try files.removeItem(at: folder(id)) }
  func clear() throws {
    if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
  }
}
