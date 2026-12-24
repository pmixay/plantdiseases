import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PlantCore

final class LeafReviewTests: XCTestCase {
  private let box = LiveBox(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9, score: 1)
  private func photo(_ id: Int = 1, at time: Int = 10) -> LeafPhoto {
    LeafPhoto(id: id, time: time, target: box, jpeg: LeafFake.jpeg(tag: id))
  }
  private func answer(_ key: String = "pests", _ score: Float = 0.85, family: String = "gamma") -> Diagnosis {
    var d = Diagnosis(class_name: key, disease_name: "Leaf", confidence: score, verdict_status: "accepted",
                      family: family, is_healthy: key == "healthy")
    var probs = Dictionary(uniqueKeysWithValues: Diagnosis.labels.map { ($0, Float(0)) })
    probs[key] = score
    probs[key == "healthy" ? "pests" : "healthy"] = 1 - score
    d.all_probs = probs
    d.top_k = [Diagnosis.Candidate(class: key, confidence: score)]
    d.requested_family = family
    d.detection = Diagnosis.Detection(is_diseased: key != "healthy", image_width: 800, image_height: 600, regions: [])
    return d
  }
  private func batch(_ count: Int = 2) -> LeafSubmission {
    LeafSubmission(photos: (0..<count).map { photo($0+1) }, overview: LeafFake.jpeg(tag: 99), outlines: [],
                   metrics: LeafMetrics())
  }

  func testFamilyAgreementConfidenceWarningsPredictionSetAndAbstentions() {
    for family in ["frontier", "gamma"] {
      let valid = answer("pests", 0.75, family: family)
      XCTAssertTrue(LeafAnswer(photo(), valid).certain)
      var d = valid
      d.warnings = ["low_confidence"]
      XCTAssertFalse(LeafAnswer(photo(), d).certain)
      XCTAssertNotNil(LeafAnswer(photo(), d).answer)
      d = valid
      d.prediction_set = Diagnosis.Prediction(classes: ["pests", "healthy"])
      XCTAssertFalse(LeafAnswer(photo(), d).certain)
      d.prediction_set = Diagnosis.Prediction(classes: ["pests"])
      XCTAssertTrue(LeafAnswer(photo(), d).certain)
      d.detection?.is_diseased = false
      XCTAssertFalse(LeafAnswer(photo(), d).certain)
      let unsafe: [(inout Diagnosis) -> Void] = [
        { $0.abstained = true }, { $0.available = false }, { $0.abstention_reason = "ood" },
        { $0.warnings = ["nap_ood_gated"] }, { $0.family = "aqua" }, { $0.requested_family = "aqua" },
        { $0.family_fallback_reason = "unavailable" }, { $0.verdict_status = "abstained" },
        { $0.all_probs = ["pests": 1] }, { $0.confidence = 0.01 }, { $0.top_k = [] },
        { $0.is_healthy = true }, { $0.detection = nil }, { $0.detection?.image_width = 1025 }
      ]
      for change in unsafe {
        var changed = valid
        change(&changed)
        XCTAssertNil(LeafAnswer(photo(), changed).answer)
      }
    }
  }

  func testLeafCropAndWideAttribution() {
    let subject = Diagnosis.Detection.Region(x: 80, y: 60, width: 640, height: 480)
    let other = Diagnosis.Detection.Region(x: 0, y: 0, width: 40, height: 30)
    var d = answer()
    d.detection?.regions = [subject, other]
    d.detection?.primary_region = subject
    XCTAssertTrue(LeafAnswer(photo(), d).certain)
    d.detection?.primary_region = other
    XCTAssertNil(LeafAnswer(photo(), d).answer)
    d.detection?.regions = [subject]
    XCTAssertNil(LeafAnswer(photo(), d).answer)
    let wide = LiveBox(left: 0.1, top: 0.1, right: 0.8, bottom: 0.8, score: 1)
    d.detection?.primary_region = subject
    XCTAssertEqual(d.detection?.matchesLeaf(wide), true)
    d.detection?.regions = [subject, other]
    XCTAssertEqual(d.detection?.matchesLeaf(wide), false)
    XCTAssertEqual(answer().detection?.matchesLeaf(wide), false)
    let r = wide.crop(800, 600, margin: 0.1)
    let target = wide.relative(to: r, width: 800, height: 600)
    XCTAssertTrue(target.valid)
    XCTAssertGreaterThan(target.width * target.height, 0.6)
  }

  func testCombinedVotesStrongestCountMeanAndStableTie() {
    func combine(_ answers: [Diagnosis?]) -> LeafSummary {
      LeafSummary(answers.enumerated().map { LeafAnswer(photo($0.offset+1), $0.element) })
    }
    let h = answer("healthy", 0.9), a = answer("leaf_spot", 0.84), b = answer("pests", 0.91)
    XCTAssertNil(combine([]).main)
    XCTAssertEqual(combine([h, answer("healthy", 0.99)]).main?.id, 2)
    XCTAssertEqual(combine([h,h,h,a]).main?.id, 4)
    XCTAssertEqual(combine([b,a,a,h]).main?.id, 2)
    XCTAssertEqual(combine([answer("leaf_spot", 0.99), answer("leaf_spot", 0.76), b,b]).main?.id, 3)
    XCTAssertEqual(combine([b,answer("leaf_spot", 0.91)]).main?.id, 1)
    XCTAssertNil(combine([h,nil,nil]).main)
    XCTAssertEqual(combine([b,nil,nil]).unresolved, 2)
    let weak = answer("pests", 0.7), weakHealthy = answer("healthy", 0.7)
    XCTAssertEqual(combine([weak,weak,a]).main?.id, 3)
    XCTAssertEqual(combine([weak,h]).main?.id, 2)
    XCTAssertEqual(combine([weak,weakHealthy]).main?.id, 1)
    XCTAssertEqual(combine([weakHealthy,weak,weakHealthy]).main?.healthy, true)
    XCTAssertEqual(combine([weakHealthy,nil]).main?.certain, false)
    var rejected = b
    rejected.abstained = true
    XCTAssertNil(combine([rejected]).main)
    XCTAssertEqual(combine([rejected,weak]).diseases.first?.count, 1)
  }

  func testOneIdForEveryRequestBatchOrderAndNoPartialMerge() throws {
    let review = batch()
    XCTAssertNil(review.identify(locale: "ru"))
    let confirm = try review.confirm()
    XCTAssertEqual(confirm.url?.path, "/api/live/confirm")
    let text = String(decoding: try XCTUnwrap(confirm.httpBody), as: UTF8.self)
    XCTAssertEqual(text.components(separatedBy: "name=\"frames\"").count, 3)
    let again = try review.confirm()
    let response = LeafBatch(available: true, results: [answer(family: "frontier"),answer("healthy")])
    let record = try review.merge(response)
    XCTAssertEqual(record.rows.map(\.certain), [true,true])
    XCTAssertEqual(record.rows.first?.answer?.family, "frontier")
    XCTAssertThrowsError(try review.merge(response))
    XCTAssertThrowsError(try review.confirm())
    let identify = try XCTUnwrap(review.identify(locale: "ru"))
    XCTAssertEqual(identify.url?.path, "/api/live/identify")
    XCTAssertEqual(MeteredDenial.feature(of: identify.url), .live)
    for request in [confirm,again,identify] {
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Idempotency-Key"), review.id.uuidString)
    }
    XCTAssertNil(review.identify(locale: "ru"))
    let partial = batch()
    XCTAssertThrowsError(try partial.merge(response))
    _ = try partial.confirm()
    XCTAssertThrowsError(try partial.merge(LeafBatch(available: true, results: [answer()])))
    XCTAssertThrowsError(try partial.merge(response))
    XCTAssertNil(partial.identify(locale: "en"))
    XCTAssertEqual(again.value(forHTTPHeaderField: "Accept"), "application/x-ndjson")
    XCTAssertThrowsError(try batch(0).confirm())
    XCTAssertThrowsError(try batch(9).confirm())
    XCTAssertFalse(LeafPhoto(id: 1, time: 0, target: box, jpeg: Data(count: 1048577)).usable)
  }

  func testOnlyPhotosTheServerTakesAreSent() throws {
    let off = LiveBox(left: 0.5, top: 0.5, right: 1.2, bottom: 0.9, score: 1)
    let bad = [LeafFake.jpeg(1025, 600), LeafFake.jpeg(600, 1025), LeafFake.jpeg(47, 600), Data([1]),
               Data(), LeafFake.jpeg() + Data(count: 1048576)]
    var photos = bad.enumerated().map { LeafPhoto(id: $0.offset, time: 0, target: box, jpeg: $0.element) }
    photos.append(LeafPhoto(id: 20, time: 0, target: off, jpeg: LeafFake.jpeg()))
    let none = LeafSubmission(photos: photos, overview: nil, outlines: [], metrics: LeafMetrics())
    XCTAssertTrue(none.photos.isEmpty)
    XCTAssertThrowsError(try none.confirm())
    photos.append(photo(30))
    let one = LeafSubmission(photos: photos, overview: Data([1]), outlines: [], metrics: LeafMetrics())
    XCTAssertEqual(one.photos.map(\.id), [30])
    _ = try one.confirm()
    _ = try one.merge(LeafBatch(available: true, results: [answer()]))
    XCTAssertNil(one.identify(locale: "en"))
    XCTAssertEqual(LeafPhoto.pixels(LeafFake.jpeg(1024, 48))?.width, 1024)
    // Tables before the frame header, and a file cut inside them.
    let table = Data([0xFF, 0xC4, 0, 4, 9, 9])
    let late = Data([0xFF, 0xD8]) + table + LeafFake.jpeg(320, 240).dropFirst(2)
    XCTAssertEqual(LeafPhoto.pixels(late)?.height, 240)
    XCTAssertNil(LeafPhoto.pixels(late.prefix(12)))
  }

  func testMalformedRowCannotShiftAnAnswerToAnotherLeaf() throws {
    let good = String(decoding: try JSONEncoder().encode(answer()), as: UTF8.self)
    let payload = #"{"available":true,"results":[{"confidence":"wrong"},\#(good),null]}"#
    let response = try JSONDecoder().decode(LeafBatch.self, from: Data(payload.utf8))
    let review = batch(3)
    _ = try review.confirm()
    let record = try review.merge(response)
    XCTAssertEqual(record.summary.unresolved, 2)
    XCTAssertEqual(record.summary.main?.id, 2)
    let invalid = batch(1)
    _ = try invalid.confirm()
    XCTAssertThrowsError(try invalid.merge(LeafBatch(available: true, results: [Diagnosis(available: false)])))
    XCTAssertNil(invalid.identify(locale: "en"))
  }

  func testEvidenceGainIndependenceCapAndPriority() {
    func observe(_ leaf: LeafEvidence, _ time: Int, _ size: Int, _ p: Float, _ hash: UInt64?,
                 pose: LeafPose? = nil, fail: Bool = false) {
      let q = LeafQuality(side: size, variance: 200, exposure: 0.5)
      let look = LeafLook(quality: q, probabilities: ["healthy": p, "pests": 1-p],
                          abstained: false, hash: hash, pose: pose)
      leaf.observe(look, at: time) { fail ? nil : self.photo(leaf.id, at: time) }
    }
    let leaf = LeafEvidence(1)
    observe(leaf, 10, 160, 1, 0)
    observe(leaf, 20, 180, 1, .max)
    XCTAssertEqual(leaf.photo?.time, 10)
    observe(leaf, 30, 240, 1, 0)
    XCTAssertEqual(leaf.views, 1)
    XCTAssertEqual(leaf.photo?.time, 30)
    observe(leaf, 40, 320, 1, .max, fail: true)
    XCTAssertEqual(leaf.photo?.time, 30)
    XCTAssertEqual(leaf.rank, .healthy)
    observe(leaf, 50, 320, 1, nil)
    XCTAssertEqual(leaf.views, 2)
    observe(leaf, 45, 320, 0, 0xffff)
    XCTAssertEqual(leaf.views, 2)
    observe(leaf, 60, 220, 0, 0xffff)
    XCTAssertEqual(leaf.rank, .suspicious)
    XCTAssertEqual(leaf.views, 3)
    let other = LeafEvidence(2)
    for (i, angle) in [355,5,20,40,60,90].enumerated() {
      observe(other, i, 240, 1, nil, pose: LeafPose(angle: Float(angle), distance: 1))
    }
    XCTAssertEqual(other.views, 4)
    let above = LeafEvidence(3)
    for i in 0..<4 {
      observe(above, i, 240, 1, nil, pose: LeafPose(angle: Float(i * 90), distance: 1, elevation: 85))
    }
    XCTAssertEqual(above.views, 1)
    observe(above, 4, 240, 1, nil, pose: LeafPose(angle: 0, distance: 1, elevation: 65))
    XCTAssertEqual(above.views, 2)
    XCTAssertTrue(leaf.precedes(other))
    other.chosen = true
    XCTAssertTrue(other.precedes(leaf))
    XCTAssertEqual(LeafLook.risk(["healthy": 0.8, "unknown": 0.1, "pests": 0.05, "leaf_spot": 0.05]), 0.05)
    let q = LeafQuality(side: 240, variance: 200, exposure: 0.5)
    for bad: [String: Float] in [[:], ["": 1], ["pests": .nan], ["pests": 0.6], ["unknown": 1],
                                 ["not_a_plant": 0.5, "healthy": 0.5]] {
      XCTAssertFalse(LeafLook(quality: q, probabilities: bad, abstained: false).accepted)
    }
  }

  func testUnresolvedConfirmationSurvivesInterruptedSpeciesLookup() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root)
    let request = batch(1)
    _ = try request.confirm()
    var rejected = answer()
    rejected.verdict_status = "abstained"
    let record = try request.merge(LeafBatch(available: true, results: [rejected]))
    try await archive.save(record, thumbnails: [])
    let reopened = try await archive.open(record.id)
    XCTAssertNil(reopened.species)
    XCTAssertNil(reopened.summary.main)
    XCTAssertEqual(reopened.summary.unresolved, 1)
    try await archive.delete(record.id)
    do {
      try await archive.replaceSpecies(record.id, species: "Late", common: nil)
      XCTFail("Recreated a deleted result")
    } catch {}
    let cards = try await archive.list()
    XCTAssertTrue(cards.isEmpty)
  }

  func testHistoryRoundTripAndImageFreeReport() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root)
    let request = batch()
    _ = try request.confirm()
    let record = try request.merge(LeafBatch(available: true, results: [answer(), answer("healthy")]))
    try await archive.save(record, thumbnails: [])
    let cards = try await archive.list()
    XCTAssertEqual(cards.map(\.id), [record.id])
    XCTAssertTrue(HistoryScan.list([], cards, filter: .healthy).isEmpty)
    XCTAssertEqual(HistoryScan.list([], cards, filter: .diseased).count, 1)
    try await archive.replaceSpecies(record.id, species: "Test", common: "Plant")
    let updated = try await archive.list()
    XCTAssertEqual(updated.map(\.id), [record.id])
    let reopened = try await archive.open(record.id)
    XCTAssertEqual(reopened.species, "Test")
    XCTAssertEqual(reopened.common, "Plant")
    XCTAssertEqual(reopened.summary.main?.answer?.class_name, "pests")
    XCTAssertEqual(reopened.photos[0].jpeg, record.photos[0].jpeg)
    let report = String(decoding: try JSONEncoder().encode(record.metrics), as: UTF8.self)
    for token in ["jpeg","world","overview","actorID","location",record.id.uuidString] {
      XCTAssertFalse(report.contains(token))
    }
    try await archive.delete(record.id)
    let after = try await archive.list()
    XCTAssertTrue(after.isEmpty)
    try await archive.save(record, thumbnails: [])
    try await archive.clear()
    let empty = try await archive.list()
    XCTAssertTrue(empty.isEmpty)
  }
}
