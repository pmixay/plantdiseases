import XCTest

@testable import PlantCore

/// Android's `LiveReviewTest`. Three photos of two leaves: leaf 1, leaf 2, and leaf 1 from a
/// second side.
@MainActor
final class LiveReviewTests: XCTestCase {
  private let pests = liveAnswer("pests")
  private let healthy = liveAnswer("healthy")

  private func open() -> LiveReview {
    func own(_ box: Box) -> (Diagnosis) -> Bool { { $0.canConfirmLeaf(box) } }
    return LiveReview(frames: [
      LiveFrame(leaf: 1, box: resultBox, band: 2, jpeg: Data([1]), confirm: own(resultBox)),
      LiveFrame(leaf: 2, box: resultBox, audit: true, jpeg: Data([2]), confirm: own(resultBox)),
      LiveFrame(leaf: 1, box: resultBox, view: 1, band: 2, jpeg: Data([11])),
    ])
  }

  private func answer(_ review: LiveReview, _ results: Diagnosis...) -> LiveResultData {
    XCTAssertEqual(review.begin().map(\.leaf), [1, 2, 1])
    XCTAssertTrue(review.merge(LiveConfirmation(available: true, results: results)))
    return review.result(nil)
  }

  func testASecondPhotoBelongsToItsLeafAndIsNotAnotherLeaf() {
    let review = open()
    let data = answer(review, pests, healthy, pests)
    XCTAssertEqual(data.rows.map(\.id), [1, 2])
    XCTAssertEqual(data.combined.checked, 2)
    XCTAssertEqual(data.rows.map(\.outline), [.diseased, .healthy])
    XCTAssertEqual(data.rows.first?.band, 2)
    XCTAssertEqual(data.photo(0)(), Data([1]))
    XCTAssertEqual(data.secondPhotos[0]?(), Data([11]))
    XCTAssertNil(data.secondPhotos[1])
    XCTAssertEqual(review.outcome?.confirmed, [1: "pests", 2: "healthy"])
    XCTAssertEqual(review.outcome?.audits, [2])
    XCTAssertEqual(review.outcome?.rechecked, [])
  }

  func testTheReportNamesOnlyCertainAnswersAndTheModelsBehindThem() {
    let review = open()
    _ = review.begin()
    XCTAssertNil(review.outcome)
    let second = liveAnswer("pests", 0.9, family: "frontier")
    XCTAssertTrue(
      review.merge(
        LiveConfirmation(
          available: true, results: [liveAnswer("pests", 0.6), healthy, second],
          frontier: LiveFrontier(status: "partial"))))
    XCTAssertEqual(review.outcome?.frontierStatus, "partial")
    XCTAssertEqual(review.outcome?.confirmed, [1: "pests", 2: "healthy"])
    XCTAssertEqual(review.outcome?.rechecked, [1])
  }

  func testTwoPhotosThatNameDifferentClassesLeaveTheLeafUncertain() {
    let review = open()
    let data = answer(review, pests, healthy, healthy)
    XCTAssertEqual(data.rows[0].outline, .unsure)
    XCTAssertEqual(data.rows[0].reason, .disagree)
    XCTAssertEqual(review.outcome?.confirmed, [2: "healthy"])
  }

  func testAClearSecondPhotoAnswersForAnUnusableFirstOne() {
    let data = answer(open(), pests.with { $0.abstained = true }, healthy, pests)
    XCTAssertEqual(data.rows[0].outline, .diseased)
    XCTAssertEqual(data.rows[0].view, 1)
    XCTAssertEqual(data.photo(0)(), Data([11]))
  }

  func testTheEvidenceOfALeafHasTheLastWordAboutItsOwnPhoto() {
    let review = LiveReview(frames: [
      LiveFrame(leaf: 1, box: resultBox, jpeg: Data([1]), confirm: { _ in false })
    ])
    _ = review.begin()
    XCTAssertTrue(review.merge(LiveConfirmation(available: true, results: [pests])))
    let row = review.result(nil).rows[0]
    XCTAssertNil(row.answer)
    XCTAssertEqual(row.reason, .unconfirmed)
  }

  func testAnswersShowLeafByLeafButThePlantWaitsForAllOfThem() {
    let review = open()
    XCTAssertFalse(review.receive(0, pests))
    _ = review.begin()
    XCTAssertTrue(review.receive(2, pests))
    XCTAssertFalse(review.receive(3, pests))
    XCTAssertFalse(review.receive(-1, pests))
    let data = review.result(nil)
    XCTAssertEqual(data.rows.map(\.waiting), [false, true])
    XCTAssertEqual(data.answered, 1)
    XCTAssertFalse(data.complete)
    XCTAssertNil(data.band)
    XCTAssertNil(review.outcome)
  }

  func testALostStreamKeepsItsAnswersWithoutAPlantVerdict() {
    let review = open()
    _ = review.begin()
    _ = review.receive(0, pests)
    XCTAssertFalse(review.merge(nil))
    XCTAssertFalse(review.receive(1, healthy))
    let data = review.result(nil)
    XCTAssertFalse(data.complete)
    XCTAssertEqual(data.rows.map { $0.answer?.class_name }, ["pests", nil])
    XCTAssertFalse(data.rows.contains(where: \.waiting))
  }

  func testAPartialBatchNeverShiftsAnAnswerOntoAnotherLeaf() {
    for results in [[pests], [pests, healthy], [pests, healthy, pests, pests]] {
      let review = open()
      _ = review.begin()
      XCTAssertFalse(review.merge(LiveConfirmation(available: true, results: results)))
      XCTAssertFalse(review.complete)
      XCTAssertNil(review.outcome)
      XCTAssertTrue(review.result(nil).rows.allSatisfy { $0.answer == nil })
    }
    let closed = open()
    _ = closed.begin()
    XCTAssertFalse(closed.merge(LiveConfirmation(available: false)))
  }

  func testThePhotosGoOutOnceAndTheWideOneIsClaimedOnce() {
    let review = LiveReview(
      frames: [LiveFrame(leaf: 1, box: resultBox, jpeg: Data([1]))], overview: Data([9]))
    XCTAssertEqual(review.takePlant(), Data([9]))
    XCTAssertNil(review.takePlant())
    XCTAssertTrue(review.result(nil).rows[0].waiting)
    XCTAssertEqual(review.begin().count, 1)
    XCTAssertTrue(review.begin().isEmpty)
    XCTAssertFalse(review.result(nil, checking: false).rows[0].waiting)
    XCTAssertTrue(LiveReview(frames: []).begin().isEmpty)
  }
}
