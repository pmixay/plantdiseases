import Foundation
import XCTest

@testable import PlantCore

/// Android's `LiveCandidatesTest` and `UploadGuardTest`. A photo's bytes name it, because the
/// selection carries no time.
final class LiveCandidatesTests: XCTestCase {
  private let selector = LiveCandidates()
  private let box = Box(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9)
  private let jpeg = Data([1, 2, 3])

  private func add(
    _ ledger: EvidenceLedger, _ time: Int, _ size: Int, _ pests: Float, _ hash: Int64
  ) {
    ledger.observe(
      time, ["healthy": 1 - pests, "pests": pests], liveQuality(size), abstained: false,
      embeddingHash: hash)
  }

  private func unsure(_ risk: Float = 0.90, _ time: Int = 1) -> EvidenceLedger {
    let ledger = EvidenceLedger()
    add(ledger, time, 240, risk, 0)
    return ledger
  }

  private func healthy(_ time: Int = 1, _ risk: Float = 0.01) -> EvidenceLedger {
    let ledger = EvidenceLedger()
    add(ledger, time, 320, risk, 0)
    add(ledger, time + 1, 240, risk, -1)
    return ledger
  }

  /// One view that looks healthy. The phone cannot settle it yet.
  private func seen(_ risk: Float = 0.01) -> EvidenceLedger {
    let ledger = EvidenceLedger()
    add(ledger, 1, 300, risk, 0)
    return ledger
  }

  private func offer(
    _ id: Int, _ ledger: EvidenceLedger, _ time: Int = 1, _ bytes: [UInt8] = [1, 2, 3],
    selected: Bool = false
  ) {
    selector.offer(id, ledger, time, box, Data(bytes), selected: selected)
  }

  private func offerGreen(_ ids: ClosedRange<Int>) {
    for id in ids { offer(id, healthy(5, Float(id) / 200), 5) }
  }

  private func selected() -> [Int] { selector.select().map(\.leaf) }

  func testAGreenPlantFillsAllEightSlotsWithItsRiskiestLeaves() {
    offerGreen(1...10)
    let frames = selector.select()
    XCTAssertEqual(frames.map(\.leaf), Array((3...10).reversed()))
    XCTAssertTrue(frames.allSatisfy { $0.view == 0 && $0.audit })
    XCTAssertEqual(selector.size, 10)
    // A leaf that comes later has the same chance.
    offer(11, healthy(5, 0.09), 5)
    XCTAssertEqual(selected(), [11, 10, 9, 8, 7, 6, 5, 4])
    XCTAssertEqual(selector.size, 10)
  }

  func testEqualRisksAreRankedByViewsAndThenByTheOrderOfTheLeaves() {
    for id in 1...3 { offer(id, healthy(1, 0)) }
    let seenOften = healthy(1, 0)
    add(seenOften, 3, 180, 0, 0xffff)
    XCTAssertEqual(seenOften.verdict.independentViews, 3)
    offer(4, seenOften)
    XCTAssertEqual(selected(), [4, 1, 2, 3])
  }

  func testSuspiciousThenUnclearLeavesLeaveOnlyTheRestToHealthyOnes() {
    offerGreen(1...10)
    offer(20, seen(0.02))
    offer(21, seen(0.03))
    offer(30, unsure(0.3))
    offer(31, unsure(0.9))
    let mixed = selector.select()
    XCTAssertEqual(mixed.map(\.leaf), [31, 30, 21, 20, 10, 9, 8, 7])
    XCTAssertEqual(mixed.filter(\.audit).map(\.leaf), [10, 9, 8, 7])
    for id in 32...38 { offer(id, unsure(Float(id) / 100)) }
    XCTAssertEqual(selected(), [31, 38, 37, 36, 35, 34, 33, 32])
  }

  func testATappedLeafLeadsItsGroupAndSurvivesTrimming() {
    offerGreen(1...10)
    offer(11, healthy(5, 0.001), 5, selected: true)
    XCTAssertEqual(selected(), [11, 10, 9, 8, 7, 6, 5, 4])
    for id in 20...22 { offer(id, seen(Float(id) / 1000), selected: id == 20) }
    XCTAssertEqual(selected(), [20, 22, 21, 11, 10, 9, 8, 7])
    for id in 30...32 { offer(id, unsure(Float(id) / 100), selected: id == 30) }
    XCTAssertEqual(selected(), [30, 32, 31, 20, 22, 21, 11, 10])
  }

  /// A leaf with a photo from a second side, taken 1 ms after the first one.
  @discardableResult
  private func offerBothSides(_ id: Int, _ risk: Float, selected: Bool = false)
    -> EvidenceLedger
  {
    let ledger = EvidenceLedger()
    add(ledger, 1, 320, risk, 0)
    offer(id, ledger, 1, [UInt8(id)], selected: selected)
    add(ledger, 2, 240, risk, -1)
    var side = box
    side.left = 0.2
    selector.offer(id, ledger, 2, side, Data([UInt8(10 * id)]))
    return ledger
  }

  func testASecondViewFillsAFreePlaceAndNeverConfirmsTheLeaf() {
    let ledger = offerBothSides(1, 0.9)
    selector.markBand(1, 2)
    offer(2, unsure(0.95))
    let frames = selector.select()
    XCTAssertEqual(frames.map(\.leaf), [2, 1, 1])
    XCTAssertEqual(frames.map(\.view), [0, 0, 1])
    XCTAssertEqual(frames.map(\.band), [nil, 2, 2])
    XCTAssertEqual(frames[2].box.left, 0.2)
    XCTAssertEqual(frames[2].jpeg, Data([10]))
    XCTAssertFalse(frames[2].confirm(liveAnswer("pests")))
    XCTAssertFalse(ledger.verdict.serverConfirmed)
    XCTAssertTrue(frames[1].confirm(liveAnswer("pests")))
    XCTAssertTrue(ledger.verdict.serverConfirmed)
  }

  func testSpareSlotsGoToSecondViewsOfSuspiciousLeavesThenOfTappedOnes() {
    offerBothSides(1, 0.01)
    offerBothSides(2, 0.01, selected: true)
    offerBothSides(3, 0.9)
    for id in 4...5 { offer(id, healthy(5), 5) }
    func seconds() -> [Int] { selector.select().filter { $0.view == 1 }.map(\.leaf) }
    XCTAssertEqual(seconds(), [3, 2, 1])
    offer(6, healthy(5), 5)
    XCTAssertEqual(seconds(), [3, 2])
    offer(7, healthy(5), 5)
    XCTAssertEqual(seconds(), [3])
    offer(8, healthy(5), 5)
    XCTAssertEqual(selector.select().count, 8)
    XCTAssertTrue(seconds().isEmpty)
    // Every healthy leaf goes before any second view.
    offer(9, healthy(5), 5)
    XCTAssertEqual(selector.select().filter { $0.view == 0 }.count, 8)
  }

  func testAnEvictedPhotoCannotBlockAUsableReplacement() {
    let ledger = unsure(0.6, 0)
    offer(1, ledger, 0)
    for id in 2...11 { offer(id, unsure(1, id), id) }
    XCTAssertNil(ledger.verdict.bestTimestampMs)
    add(ledger, 12, 180, 0.6, 0)
    offer(1, ledger, 12, [7], selected: true)
    XCTAssertEqual(selector.select().first?.leaf, 1)
    XCTAssertEqual(selector.select().first?.jpeg, Data([7]))
  }

  func testSpreadSamplesLeadWithinEachGroup() {
    let (upper, lower) = (SampleRegion(band: 0), SampleRegion(band: 2))
    for id in 1...4 { offer(id, unsure(1 - Float(id) * 0.05, id), id) }
    selector.markSample(2, upper)
    selector.markSample(3, upper)
    selector.markSample(4, lower)
    XCTAssertEqual(selected(), [2, 4, 3, 1])
    for id in 11...14 { offer(id, healthy(5, Float(20 - id) / 200), 5) }
    selector.markSample(12, upper)
    selector.markSample(13, upper)
    selector.markSample(14, lower)
    XCTAssertEqual(selected(), [2, 4, 3, 1, 12, 14, 13, 11])
  }

  func testSeenLeafBecomesAnAuditOnlyAfterASecondViewEvenWhenItsBestPhotoDidNotChange() {
    let ledger = EvidenceLedger()
    add(ledger, 1, 320, 0.01, 0)
    offer(1, ledger)
    XCTAssertEqual(selector.select().map(\.audit), [false])
    add(ledger, 2, 240, 0.01, -1)
    let audit = selector.select()
    XCTAssertEqual(audit.map(\.audit), [true])
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 1)
    XCTAssertTrue(audit[0].confirm(liveAnswer("pests")))
    XCTAssertEqual(ledger.verdict.state, .diseased)
    XCTAssertFalse(audit[0].confirm(liveAnswer("pests")))
    XCTAssertTrue(selector.select().isEmpty)
  }

  func testAHealthyAnswerNeverTurnsALeafRed() {
    let ledger = unsure()
    offer(1, ledger)
    XCTAssertTrue(selector.select()[0].confirm(liveAnswer("healthy")))
    XCTAssertEqual(ledger.verdict.state, .healthy)
  }

  func testChangedLocalVerdictRejectsStaleAuditAndUpdatesPriority() {
    let ledger = healthy()
    offer(1, ledger)
    let old = selector.select()[0]
    add(ledger, 3, 180, 0.95, 0xffff)
    XCTAssertFalse(old.confirm(liveAnswer("pests")))
    let current = selector.select()[0]
    XCTAssertFalse(current.audit)
    var refused = liveAnswer("pests")
    refused.abstained = true
    XCTAssertFalse(current.confirm(refused))
    XCTAssertTrue(current.confirm(liveAnswer("pests")))
  }

  func testNewerFrameReplacesOldOneAndClearingRejectsRepliesFromPreviousPass() {
    let ledger = unsure()
    offer(1, ledger)
    let old = selector.select()[0]
    add(ledger, 2, 320, 0.99, -1)
    XCTAssertTrue(selector.select().isEmpty)
    offer(1, ledger, 2, [4])
    offer(1, ledger, 1)
    let frames = selector.select()
    XCTAssertEqual(frames.map(\.jpeg), [Data([4]), jpeg])
    XCTAssertFalse(old.confirm(liveAnswer("pests")))
    selector.clear()
    offer(1, unsure())
    XCTAssertFalse(frames[0].confirm(liveAnswer("pests")))
    XCTAssertFalse(ledger.verdict.serverConfirmed)
  }

  func testRejectsInvalidOrOversizedFrames() {
    let ledger = unsure()
    var outside = box
    outside.top = -1
    selector.offer(1, ledger, 1, box, Data())
    selector.offer(1, ledger, 1, box, Data(count: 1024 * 1024 + 1))
    selector.offer(1, ledger, 1, outside, jpeg)
    selector.offer(1, ledger, 2, box, jpeg)
    XCTAssertTrue(selector.select().isEmpty)
    offer(1, ledger)
    XCTAssertEqual(selector.select().map(\.jpeg), [jpeg])
  }

  func testThePhotoNeedsItsSizeItsBoxAndAGoodFrame() {
    func accepts(
      _ bytes: Int = 3, width: Int = 1024, height: Int = 1024,
      of quality: Quality = liveQuality(160)
    ) -> Bool {
      UploadGuard.accepts(
        LeafPhoto(jpeg: Data(count: bytes), box: box, width: width, height: height), quality)
    }
    XCTAssertTrue(accepts())
    XCTAssertTrue(accepts(1_048_576))
    XCTAssertFalse(accepts(1_048_577))
    XCTAssertFalse(accepts(0))
    XCTAssertFalse(accepts(width: 1025))
    XCTAssertFalse(accepts(height: 1025))
    XCTAssertFalse(accepts(of: liveQuality(159)))
    XCTAssertFalse(accepts(of: liveQuality(blur: 49)))
    XCTAssertFalse(accepts(of: liveQuality(light: 0.1)))
    XCTAssertFalse(
      UploadGuard.sendable(jpeg, Box(left: 0.5, top: 0.1, right: 0.5, bottom: 0.9)))
  }
}
