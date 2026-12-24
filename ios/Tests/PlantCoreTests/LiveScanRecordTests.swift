import XCTest

@testable import PlantCore

/// Android's `LiveScanStoreTest`: finished live scans on the phone, and their place in the
/// garden and the history.
@MainActor
final class LiveScanStoreTests: XCTestCase {
  private let pass = UUID()
  private let spots = liveAnswer("leaf_spot", 0.9).with {
    $0.disease_name = "Leaf spot"
    $0.disease_name_ru = "Пятнистость листьев"
    $0.scan_id = "community"
    $0.feedback_receipt = "receipt"
  }
  private lazy var leaves = [
    liveLeaf(8, spots), liveLeaf(3, blurryAnswer), liveLeaf(5, nil),
  ]
  private let photos: [LivePhoto] = (0..<3).map { index in { Data([UInt8(index)]) } }
  private var plants = Set<UUID>()

  private func open(_ root: URL) -> LiveScanStore {
    let store = LiveScanStore(root: root) { [self] in plants.contains($0) }
    store.load()
    return store
  }

  private func scan(_ id: UUID? = nil, at time: Double = 1000, plant: UUID? = nil) -> LiveScan {
    LiveScan(
      passID: id ?? pass, leaves: leaves,
      species: LiveSpecies(scientific: "Ficus lyrata", common: "Fiddle-leaf fig"),
      date: Date(timeIntervalSince1970: time), plant: plant)
  }

  private func names(_ root: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
  }

  func testASavedScanRebuildsTheSameVerdictWithoutItsCapabilities() async throws {
    let root = scratchFolder(self)
    let first = open(root)
    let saved = await first.save(scan(), overview: Data([9]), photos: photos)
    XCTAssertTrue(saved)
    // Another start of the app reads the same scan from the files.
    let store = open(root)
    let data = try XCTUnwrap(store.result(pass))
    XCTAssertEqual(data.rows.map(\.id), [8, 3, 5])
    XCTAssertEqual(data.rows.map(\.reason), leaves.map { LiveLeafRow($0).reason })
    XCTAssertEqual(data.combined.main?.disease_name_ru, "Пятнистость листьев")
    XCTAssertEqual(data.species, LiveSpecies(scientific: "Ficus lyrata", common: "Fiddle-leaf fig"))
    XCTAssertEqual(json(LiveScanRecord(leaves: data.leaves)), json(LiveScanRecord(leaves: leaves)))
    XCTAssertEqual(data.photos[1](), Data([1]))
    XCTAssertTrue(data.complete)
    let text = json(LiveScanRecord(leaves: data.leaves))
    XCTAssertFalse(text.contains("receipt") || text.contains("community"))
    let card = try XCTUnwrap(store.cards.first)
    XCTAssertEqual(card, first.cards.first)
    XCTAssertEqual(try Data(contentsOf: store.cover(card)), Data([9]))
    XCTAssertEqual(card.affected, 1)
    XCTAssertEqual(card.unresolved, 2)
    XCTAssertTrue(card.isDiseased)
    XCTAssertFalse(card.isHealthy)
  }

  func testTheReportIsKeptForSharingAndDeletedWithTheScan() async throws {
    let store = open(scratchFolder(self))
    _ = await store.save(scan(), overview: nil, photos: photos, report: Data("{}".utf8))
    XCTAssertEqual(try Data(contentsOf: store.report(pass)), Data("{}".utf8))
    store.delete(pass)
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.report(pass).path))
  }

  func testAPassIsSavedOnce() async throws {
    let store = open(scratchFolder(self))
    _ = await store.save(scan(), overview: Data([9]), photos: photos)
    let again = await store.save(scan(at: 2000), overview: Data([4]), photos: photos)
    XCTAssertTrue(again)
    XCTAssertEqual(store.cards.map(\.date), [Date(timeIntervalSince1970: 1000)])
    XCTAssertEqual(try Data(contentsOf: store.cover(store.cards[0])), Data([9]))
  }

  func testAFailedSaveLeavesNothingBehind() async throws {
    let root = scratchFolder(self)
    let store = open(root)
    let broken = await store.save(
      scan(), overview: Data([9]), photos: Array(photos.prefix(2)) + [{ nil }])
    XCTAssertFalse(broken)
    XCTAssertTrue(names(root).isEmpty)
    // The folder of the store cannot be made: a file has its name.
    let taken = scratchFolder(self)
    try Data([1]).write(to: taken)
    let blocked = open(taken)
    let saved = await blocked.save(scan(), overview: nil, photos: photos)
    XCTAssertFalse(saved)
    XCTAssertTrue(blocked.cards.isEmpty)
  }

  func testDeletingClearingAndTheStartRemovePhotosToo() async throws {
    let root = scratchFolder(self)
    let store = open(root)
    let other = UUID()
    _ = await store.save(scan(), overview: nil, photos: photos)
    _ = await store.save(scan(other, at: 2000), overview: nil, photos: photos)
    XCTAssertEqual(store.cards.map(\.passID), [other, pass])
    XCTAssertEqual(store.cover(store.cards[1]), store.leafPhoto(pass, 0))
    store.delete(pass)
    XCTAssertNil(store.card(pass))
    XCTAssertEqual(names(root), [other.uuidString.lowercased()])
    // What a killed app leaves: a folder without its card, and a half-written one.
    for name in [UUID().uuidString.lowercased(), ".\(UUID().uuidString).tmp"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    let next = open(root)
    XCTAssertEqual(names(root), [other.uuidString.lowercased()])
    XCTAssertEqual(next.cards.map(\.passID), [other])
    next.clear()
    XCTAssertTrue(next.cards.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
  }

  func testASecondViewAndTheBandComeBackWithTheirOwnPhoto() async throws {
    let root = scratchFolder(self)
    let side = Box(left: 0, top: 0, right: 1, bottom: 0.9)
    let twice = [
      liveLeaf(8, blurryAnswer, second: liveView(spots), band: 2),
      liveLeaf(3, spots, second: liveView(liveAnswer("pests"), confirmed: true, box: side)),
      liveLeaf(5, spots, band: 0),
    ]
    let seconds: [LivePhoto?] = [{ Data([10]) }, { Data([11]) }, nil]
    let scan = LiveScan(passID: pass, leaves: twice, species: nil, date: Date())
    let saved = await open(root).save(scan, overview: nil, photos: photos, secondPhotos: seconds)
    XCTAssertTrue(saved)
    let store = open(root)
    let data = try XCTUnwrap(store.result(pass))
    XCTAssertEqual(json(LiveScanRecord(leaves: data.leaves)), json(LiveScanRecord(leaves: twice)))
    XCTAssertEqual(data.rows.map(\.band), [2, nil, 0])
    XCTAssertEqual(data.secondPhotos.map { $0?() }, [Data([10]), Data([11]), nil])
    XCTAssertTrue(data.rows[0].certain)
    XCTAssertEqual(data.photo(0)(), Data([10]))
    XCTAssertEqual(data.photo(2)(), Data([2]))
    store.delete(pass)
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.secondPhoto(pass, 0).path))
  }

  func testAnUncertainVerdictIsNeverStoredAsAFact() {
    func card(_ answers: Diagnosis...) -> LiveScanCard {
      LiveScan(
        passID: UUID(), leaves: answers.enumerated().map { liveLeaf($0.offset, $0.element) },
        species: nil, date: Date()
      ).card
    }
    let disease = card(liveAnswer("pests", 0.6))
    XCTAssertTrue(disease.uncertain)
    XCTAssertTrue(disease.isDiseased)
    let doubt = liveAnswer("healthy").with { $0.warnings = ["uncertain_healthy"] }
    let healthy = card(doubt, doubt)
    XCTAssertEqual(healthy.classKey, "healthy")
    XCTAssertTrue(healthy.uncertain)
    XCTAssertFalse(healthy.isHealthy)
    XCTAssertTrue(card(liveAnswer("healthy")).isHealthy)
    XCTAssertFalse(scan().card.uncertain)
  }

  func testAPlantOwnsItsLiveScansUntilItIsDeleted() async throws {
    let root = scratchFolder(self)
    let store = open(root)
    let plant = UUID()
    let other = UUID()
    plants = [plant, other]
    let ids = (0..<3).map { _ in UUID() }
    _ = await store.save(scan(ids[0], at: 1000, plant: plant), overview: nil, photos: photos)
    _ = await store.save(scan(ids[1], at: 2000), overview: nil, photos: photos)
    _ = await store.save(scan(ids[2], at: 3000), overview: nil, photos: photos)
    XCTAssertTrue(store.attach(ids[1], to: plant))
    XCTAssertTrue(store.attach(ids[2], to: other))
    XCTAssertFalse(store.attach(UUID(), to: plant))
    XCTAssertEqual(store.scans(of: plant).map(\.passID), [ids[1], ids[0]])
    let date = Date(timeIntervalSince1970: 2000)
    XCTAssertEqual(store.previous(of: plant, before: date)?.card.passID, ids[0])
    XCTAssertNil(store.previous(of: plant, before: Date(timeIntervalSince1970: 1000)))

    plants.remove(plant)
    store.plantRemoved(plant)
    XCTAssertTrue(store.scans(of: plant).isEmpty)
    XCTAssertEqual(store.cards.count, 3)
    XCTAssertFalse(store.attach(ids[2], to: plant))
    // The links are in the files too.
    let next = open(root)
    XCTAssertEqual(next.cards.map(\.plant), [other, nil, nil])
    XCTAssertTrue(next.attach(ids[2], to: nil))
    XCTAssertNil(open(root).card(ids[2])?.plant)
  }

  func testAScanOfAPlantDeletedMeanwhileIsStillSaved() async {
    let store = open(scratchFolder(self))
    let saved = await store.save(scan(plant: UUID()), overview: nil, photos: photos)
    XCTAssertTrue(saved)
    XCTAssertEqual(store.cards.map(\.plant), [nil])
  }

  func testALateSpeciesNamesOnlyItsOwnScan() async {
    let root = scratchFolder(self)
    let store = open(root)
    let other = UUID()
    for (id, time) in [(pass, 1000.0), (other, 2000.0)] {
      let scan = LiveScan(
        passID: id, leaves: leaves, species: nil, date: Date(timeIntervalSince1970: time))
      _ = await store.save(scan, overview: nil, photos: photos)
    }
    store.setSpecies(pass, LiveSpecies(scientific: "Ficus lyrata"))
    store.setSpecies(UUID(), LiveSpecies(scientific: "Ficus elastica"))
    let next = open(root)
    XCTAssertEqual(next.card(pass)?.species, LiveSpecies(scientific: "Ficus lyrata"))
    XCTAssertNil(next.card(other)?.species)
    XCTAssertEqual(next.cards.count, 2)
  }

  func testDamagedOrNewerRecordsAreRefused() async throws {
    let data = try JSONEncoder().encode(LiveScanRecord(leaves: leaves))
    XCTAssertEqual(LiveScanRecord.read(data)?.leaves.count, 3)
    var newer = LiveScanRecord(leaves: leaves)
    newer.version = 2
    XCTAssertNil(LiveScanRecord.read(try JSONEncoder().encode(newer)))
    XCTAssertNil(LiveScanRecord.read(Data("{".utf8)))
    let store = open(scratchFolder(self))
    _ = await store.save(scan(), overview: nil, photos: photos)
    let file = store.leafPhoto(pass, 0).deletingLastPathComponent()
      .appendingPathComponent("leaves.json")
    try Data("{".utf8).write(to: file)
    XCTAssertNil(store.result(pass))
    XCTAssertNotNil(store.card(pass))
  }

  /// Android's `GalleryMergeTest`: photo and live scans share the history.
  func testBothKindsShareOneHistoryAndItsFilters() {
    func live(_ time: Double, _ answers: Diagnosis?...) -> LiveScanCard {
      LiveScan(
        passID: UUID(), leaves: answers.enumerated().map { liveLeaf($0.offset, $0.element) },
        species: nil, date: Date(timeIntervalSince1970: time)
      ).card
    }
    func photo(_ key: String, _ time: Double) -> Scan {
      var result = Diagnosis()
      result.class_name = key
      return Scan(date: Date(timeIntervalSince1970: time), result: result)
    }
    let healthy = liveAnswer("healthy")
    let sick = live(40, spots, spots, healthy)
    let unclear = live(5, nil)
    let items = MyScansModel.merged(
      [photo("healthy", 10), photo("healthy", 30), photo("not_a_plant", 35)],
      [unclear, live(20, healthy, healthy, nil), sick, live(3, nil, nil)])
    func times(_ filter: MyScansModel.Filter) -> [Double] {
      MyScansModel.filtered(items, filter).map(\.date.timeIntervalSince1970)
    }
    XCTAssertEqual(times(.all), [40, 30, 20, 10, 5, 3])
    XCTAssertEqual(times(.diseased), [40])
    XCTAssertEqual(times(.healthy), [30, 20, 10])
    XCTAssertEqual(
      items.map(\.status), [.disease, .healthy, .healthy, .healthy, .inconclusive, .inconclusive])
    XCTAssertEqual(MyScansModel.count(sick), .share(2, of: 3))
    XCTAssertEqual(MyScansModel.count(live(1, healthy, healthy, nil)), .share(2, of: 3))
    XCTAssertEqual(MyScansModel.count(unclear), .oneUnresolved)
    XCTAssertEqual(MyScansModel.count(live(1, nil, nil)), .unresolved(2))
  }

  func testTheCountLinesAreAndroidStrings() throws {
    let strings = try GeneratedResources.strings()
    for name in ["live_scan_one_unresolved", "live_scan_unresolved_count", "status_inconclusive"] {
      XCTAssertNotNil(strings.en.strings[name], name)
      XCTAssertNotNil(strings.ru.strings[name], name)
    }
  }
}
