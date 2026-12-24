import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PlantCore

/// Leaves and answers for the live scan tests.
enum LeafFake {
  static let box = LiveBox(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9, score: 1)

  /// Only the header of a picture: enough for its size.
  static func jpeg(_ width: Int = 800, _ height: Int = 600, tag: Int = 0) -> Data {
    let w = UInt16(width), h = UInt16(height)
    return Data([0xFF, 0xD8, 0xFF, 0xC0, 0, 17, 8, UInt8(h >> 8), UInt8(h & 255), UInt8(w >> 8),
                 UInt8(w & 255), 3, UInt8(tag)])
  }

  static func answer(_ key: String = "pests", _ score: Float = 0.9) -> Diagnosis {
    var d = Diagnosis(class_name: key, disease_name: key, confidence: score, verdict_status: "accepted",
                      family: "gamma", is_healthy: key == "healthy")
    var probs = Dictionary(uniqueKeysWithValues: Diagnosis.labels.map { ($0, Float(0)) })
    probs[key] = score
    probs[key == "healthy" ? "pests" : "healthy"] = 1 - score
    d.all_probs = probs
    d.top_k = [Diagnosis.Candidate(class: key, confidence: score)]
    d.requested_family = "gamma"
    d.detection = Diagnosis.Detection(is_diseased: key != "healthy", image_width: 800, image_height: 600, regions: [])
    return d
  }

  /// One leaf per letter: "s" sick, "h" healthy, "u" unclear, with its band.
  static func record(_ leaves: [(String, Int?)], id: UUID = UUID(), date: Date = Date(), plant: UUID? = nil) -> LeafRecord {
    let photos = leaves.enumerated().map {
      LeafPhoto(id: $0.offset, time: 0, target: box, jpeg: jpeg(tag: $0.offset), band: $0.element.1)
    }
    let results = leaves.map { answer($0.0 == "h" ? "healthy" : "pests", $0.0 == "u" ? 0.6 : 0.9) }
    return LeafRecord(id: id, date: date, photos: photos, overview: nil, outlines: [], results: results,
                      metrics: LeafMetrics(), plant: plant)
  }
}

final class LeafLinkTests: XCTestCase {
  func testAccessFollowsTheServerAndNeverAsksForMoreThanItSays() {
    func offer(_ json: String) throws -> Bool {
      try JSONDecoder().decode(Capabilities.self, from: Data(json.utf8)).liveScanOpen
    }
    XCTAssertTrue(try offer(#"{"families":[],"live_scan":{"available":true,"access":"all","coreml":true}}"#))
    // The last three: the server has Android's models and not the iPhone's, or does not say.
    let answers: [String] = [
      #"{"available":true,"access":"admin","coreml":true}"#, #"{"available":false,"access":"all","coreml":true}"#,
      #"{"available":true,"coreml":true}"#, #"{"access":"all","coreml":true}"#, "null", "7",
      #"{"available":true,"access":"all","coreml":false}"#, #"{"available":true,"access":"all","coreml":null}"#,
      #"{"available":true,"access":"all"}"#]
    for closed in answers {
      XCTAssertFalse(try offer(#"{"families":[],"live_scan":\#(closed)}"#))
    }
    XCTAssertFalse(try offer(#"{"families":[]}"#))
    XCTAssertFalse(LeafAccess().scan)
    XCTAssertTrue(LeafAccess(open: true).scan)
    XCTAssertTrue(LeafAccess(admin: true).scan)
  }

  func testRefusalCountsOnlyForASettledAccount() {
    for error in [APIError.signInRequired, .server(403, "live_scan_admin_only")] {
      XCTAssertTrue(LeafAccess.refused(error, owner: nil, account: .guest))
      XCTAssertFalse(LeafAccess.refused(error, owner: nil, account: .restoring))
      XCTAssertTrue(LeafAccess.refused(error, owner: "a", account: .member(LeafUploadTests.profile("a"))))
      XCTAssertFalse(LeafAccess.refused(error, owner: "a", account: .guest))
    }
    for error in [APIError.server(500), .quota] {
      XCTAssertFalse(LeafAccess.refused(error, owner: nil, account: .guest))
    }
  }

  func testGuestPassHasNoOwnerAndAMembersPassEndsWithTheMember() {
    let member = AccountPhase.member(LeafUploadTests.profile("a"))
    for phase in [AccountPhase.guest, .restoring, member] { XCTAssertTrue(phase.holds(nil)) }
    XCTAssertTrue(member.holds("a"))
    XCTAssertFalse(member.holds("b"))
    XCTAssertFalse(AccountPhase.guest.holds("a"))
    XCTAssertTrue(AccountPhase.restoring.holds("a"))
  }

  func testOnlyAPhoneHeldUprightTellsUpFromDown() {
    // Degrees from upright, down or up and to the side, as gravity in the phone's axes.
    func gravity(down: Float, side: Float = 0) -> LeafPoint {
      let a: Float = down * .pi / 180
      let b: Float = side * .pi / 180
      let level: Float = cos(a)
      let x: Float = level * sin(b)
      let y: Float = level * cos(b)
      let z: Float = sin(a)
      return LeafPoint(x, -y, -z)
    }
    let straight: [Float] = [0, 14.9, -14.9]
    for angle in straight {
      let down: LeafPoint = gravity(down: angle)
      let harder: LeafPoint = 9.81 * down
      XCTAssertTrue(LeafBand.upright(down), "\(angle)")
      XCTAssertTrue(LeafBand.upright(harder), "\(angle)")
      XCTAssertTrue(LeafBand.upright(gravity(down: 0, side: angle)), "\(angle)")
    }
    let tilted: [Float] = [15.1, -15.1, 45, 90, 180]
    for angle in tilted {
      XCTAssertFalse(LeafBand.upright(gravity(down: angle)), "\(angle)")
      XCTAssertFalse(LeafBand.upright(gravity(down: 0, side: angle)), "\(angle)")
    }
    XCTAssertFalse(LeafBand.upright(gravity(down: 12, side: 12)))
    let unknown: [LeafPoint?] = [nil, .zero, LeafPoint(.nan, -1, 0)]
    for value in unknown { XCTAssertFalse(LeafBand.upright(value)) }
  }

  func testThirdsOfTheCollectedLeaves() {
    func picture(_ tops: [Float?], _ height: Float = 0.2, width: Float = 0.2) -> [Int?] {
      let boxes: [LiveBox?] = tops.map { top in
        top.map { LiveBox(left: 0, top: $0, right: width, bottom: $0 + height, score: 1) }
      }
      return LeafBand.thirds(boxes, aspect: 0.75)
    }
    XCTAssertEqual(picture([0.1, 0.4, nil, 0.7]), [0, 1, nil, 2])
    XCTAssertEqual(picture([0.7, 0.1, 0.2]), [2, 0, 0])
    XCTAssertEqual(picture([0.1, 0.4, 0.45], 0.3), [0, 2, 2])
    XCTAssertEqual(picture([0.1, 0.4, 0.45], 0.4), [nil, nil, nil])
    // A foreshortened leaf is as long as it is wide, in heights of the picture.
    XCTAssertEqual(picture([0.1, 0.4, 0.45], 0.1, width: 0.44), [0, 2, 2])
    XCTAssertEqual(picture([0.1, 0.4, 0.45], 0.1, width: 0.5), [nil, nil, nil])
    XCTAssertEqual(picture([0.1, 0.7, nil, nil]), [nil, nil, nil, nil])
    XCTAssertEqual(picture([0.5]), [nil])
    XCTAssertEqual(picture([]), [])
    XCTAssertEqual(LeafBand.thirds(heights: [1.2, 0.9, 0.3]), [0, 1, 2])
    XCTAssertEqual(LeafBand.thirds(heights: [0.5, 0.54]), [nil, nil])
    XCTAssertEqual(LeafBand.thirds(heights: [1.2, nil, nil, 0.3]), [nil, nil, nil, nil])
  }

  func testBandNeedsThreeSickLeavesMostOfThemThereAndALeafElsewhere() {
    func band(_ leaves: [(String, Int?)]) -> Int? { LeafBand.affected(LeafFake.record(leaves).rows) }
    XCTAssertEqual(band([("s", 2), ("s", 2), ("s", 2), ("h", 0)]), 2)
    XCTAssertEqual(band([("s", 2), ("s", 2), ("s", 2), ("s", 0)]), 2)
    XCTAssertNil(band([("s", 2), ("s", 2), ("s", 2), ("h", 2)]))
    XCTAssertNil(band([("s", 2), ("s", 2), ("h", 0)]))
    XCTAssertNil(band([("s", 2), ("s", 2), ("s", 0), ("h", 0)]))
    XCTAssertNil(band([("s", 2), ("s", 2), ("u", 2), ("h", 0)]))
    XCTAssertNil(band([("s", 2), ("s", 2), ("s", 2), ("u", 0)]))
    XCTAssertNil(band([("s", 2), ("s", 2), ("s", nil), ("h", 0)]))
  }

  func testComparisonCountsCertainAnswersOnly() throws {
    func record(_ text: String) -> LeafRecord { LeafFake.record(text.map { (String($0), nil) }) }
    let both = try XCTUnwrap(LeafComparison(record("sshhhhhu"), before: record("ssssshhh")))
    XCTAssertEqual([both.now.affected, both.now.clear, both.now.unclear], [2, 7, 1])
    XCTAssertEqual([both.before.affected, both.before.clear, both.before.unclear], [5, 8, 0])
    XCTAssertNotNil(LeafComparison(record("su"), before: record("h")))
    XCTAssertNil(LeafComparison(record("suu"), before: record("h")))
    XCTAssertNil(LeafComparison(record("h"), before: record("suu")))
    XCTAssertNil(LeafComparison(record("u"), before: record("h")))
  }

  func testGardenLinkSurvivesSpeciesAndEndsWithThePlant() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root), plant = UUID(), other = UUID()
    let start = Date(timeIntervalSince1970: 1_000_000)
    let first = LeafFake.record([("s", 0)], date: start, plant: plant)
    let foreign = LeafFake.record([("s", 0)], date: start.addingTimeInterval(10), plant: other)
    let last = LeafFake.record([("h", 1)], date: start.addingTimeInterval(20))
    for record in [first, foreign, last] { try await archive.save(record, thumbnails: []) }
    var opened = try await archive.open(last.id)
    XCTAssertNil(opened.plant)
    let none = try await archive.previous(opened)
    XCTAssertNil(none)
    try await archive.attach(last.id, to: plant)
    try await archive.replaceSpecies(last.id, species: "Ficus", common: nil)
    opened = try await archive.open(last.id)
    XCTAssertEqual(opened.plant, plant)
    XCTAssertEqual(opened.photos.first?.band, 1)
    let previous = try await archive.previous(opened)
    XCTAssertEqual(previous?.id, first.id)
    opened = try await archive.open(first.id)
    let oldest = try await archive.previous(opened)
    XCTAssertNil(oldest)
    try await archive.detach(plant)
    let cards = try await archive.list()
    XCTAssertEqual(cards.map(\.plant), [nil, other, nil])
    opened = try await archive.open(first.id)
    XCTAssertNil(opened.plant)
  }

  func testArchivesOfTheFirstVersionOpen() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let record = LeafFake.record([("s", 1), ("h", 0)], plant: UUID())
    let archive = LeafArchive(root: root)
    try await archive.save(record, thumbnails: [Data([1])])
    let folder = root.appendingPathComponent("live-scans").appendingPathComponent(record.id.uuidString)
    for (name, extra) in [("result-v1", ["plant", "band", "track_temperature"]), ("card-v1", ["plant"])] {
      let file = folder.appendingPathComponent(name)
      func strip(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(strip) }
        guard let fields = value as? [String: Any] else { return value }
        return fields.filter { !extra.contains($0.key) }.mapValues(strip)
      }
      let old = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
      try PropertyListSerialization.data(fromPropertyList: strip(old), format: .binary, options: 0).write(to: file)
    }
    let cards = try await archive.list()
    XCTAssertEqual(cards.map(\.plant), [nil])
    let opened = try await archive.open(record.id)
    XCTAssertEqual(opened.rows.map(\.certain), [true, true])
    XCTAssertNil(opened.photos[0].band)
    XCTAssertNil(opened.metrics.track_temperature)
    XCTAssertEqual(opened.metrics.report.track_temperature, 1)
  }

  func testUncertainScansAreNeitherHealthyNorDiseased() {
    let cards = ["h", "s", "u"].map { LeafCard(LeafFake.record([($0, nil)]), thumbnails: []) }
    func ids(_ filter: MyScansModel.Filter) -> Set<UUID> { Set(HistoryScan.list([], cards, filter: filter).map(\.id)) }
    XCTAssertEqual(ids(.all).count, 3)
    XCTAssertEqual(ids(.healthy), [cards[0].id])
    XCTAssertEqual(ids(.diseased), [cards[1].id])
  }

  func testDoctorLearnsShareBandAndDoubtInTokens() throws {
    var record = LeafFake.record([("s", 2), ("s", 2), ("s", 2), ("h", 0)], plant: UUID())
    record.species = "Ficus"
    let scan = try XCTUnwrap(record.asScan)
    XCTAssertEqual([scan.id, scan.plantID], [record.id, record.plant])
    let context = DoctorChat.context(scan.result, russian: false)
    XCTAssertEqual(context["class_name"] as? String, "pests")
    XCTAssertEqual(context["species"] as? String, "Ficus")
    XCTAssertEqual(context["warnings"] as? [String], [
      "live_scan_of_several_leaves", "leaves_with_this_finding:3_of_4", "damage_mostly_on:lower_leaves"])
    let unsure = try XCTUnwrap(LeafFake.record([("u", nil)]).asScan)
    XCTAssertEqual(unsure.result.warnings?.last, "finding_not_certain")
    var rejected = LeafFake.answer()
    rejected.abstained = true
    let unclear = LeafRecord(id: UUID(), date: Date(), photos: record.photos, overview: nil, outlines: [],
                             results: record.photos.map { _ in rejected }, metrics: LeafMetrics())
    XCTAssertNil(unclear.asScan)
  }
}
