import Foundation
import XCTest

@testable import PlantCore

func liveQuality(_ side: Int = 320, blur: Double = 200, light: Float = 0.5) -> Quality {
  Quality(cropShortSidePx: side, blurVariance: blur, exposure: light)
}

func livePose(_ azimuth: Float, _ distance: Float = 1, elevation: Float = 0) -> LeafPose {
  LeafPose(azimuthDegrees: azimuth, distanceMeters: distance, elevationDegrees: elevation)
}

/// Android's `EvidenceLedgerTest`.
final class LiveEvidenceTests: XCTestCase {
  private let ledger = EvidenceLedger()
  private let healthy: [String: Float] = ["healthy": 0.95, "pests": 0.05]
  private let sick: [String: Float] = ["healthy": 0.1, "pests": 0.9]

  @discardableResult
  private func look(
    _ time: Int, _ votes: [String: Float]? = nil, _ quality: Quality = liveQuality(),
    hash: Int64? = nil, pose: LeafPose? = nil, in other: EvidenceLedger? = nil,
    abstained: Bool = false, isolated: Bool = false, complete: Bool = true, stored: Bool = true
  ) -> LeafVerdict {
    (other ?? ledger).observe(
      time, votes ?? healthy, quality, abstained: abstained, embeddingHash: hash, pose: pose,
      isolated: isolated, complete: complete, canStorePhoto: { stored })
  }

  func testRepeatedFramesOnlyImproveTheBestFrame() {
    look(0, healthy, liveQuality(160), hash: 1)
    for time in 1...90 { look(time, sick, hash: 1) }
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 1)
    XCTAssertEqual(ledger.verdict.independentViews, 1)
    XCTAssertEqual(ledger.verdict.probabilities, healthy)
    XCTAssertEqual(ledger.verdict.state, .seen)
  }

  func testNeedsBothScaleAndAppearanceChangeAgainstAllPreviousViews() {
    look(0, healthy, liveQuality(200), hash: 0)
    look(1, healthy, liveQuality(200), hash: -1)
    look(2, hash: 3)
    XCTAssertEqual(ledger.verdict.independentViews, 1)
    look(3, hash: -1)
    look(4, healthy, liveQuality(200), hash: 0)
    XCTAssertEqual(ledger.verdict.independentViews, 2)
    XCTAssertEqual(ledger.verdict.state, .healthy)
  }

  func testMissingAppearanceOrPoseNeverAddsVotes() {
    look(0)
    look(1, healthy, liveQuality(200))
    XCTAssertEqual(ledger.verdict.independentViews, 1)
  }

  func testArHandlesWraparoundAndDistanceChanges() {
    look(0, pose: livePose(358))
    look(1, pose: livePose(2))
    XCTAssertEqual(ledger.verdict.independentViews, 1)
    look(2, pose: livePose(13))
    look(3, pose: livePose(8, 1.25))
    XCTAssertEqual(ledger.verdict.independentViews, 3)
  }

  func testAViewFromAlmostAboveIsNotANewOneWhenOnlyTheAzimuthJumps() {
    func view(_ time: Int, _ azimuth: Float, _ elevation: Float) -> Int {
      look(time, pose: livePose(azimuth, 0.4, elevation: elevation)).independentViews
    }
    XCTAssertEqual(view(0, 0, 86), 1)
    XCTAssertEqual(view(1, 120, 86), 1)
    XCTAssertEqual(view(2, 180, 84), 1)
    // 15 degrees between the two directions, whether the camera turned or rose.
    XCTAssertEqual(view(3, 0, 71.1), 1)
    XCTAssertEqual(view(4, 0, 71), 2)
    XCTAssertEqual(view(5, 90, 60), 3)
  }

  func testALeafCutByTheFrameEdgeIsNoIndependentViewWithoutAPose() {
    func cut(_ time: Int, _ size: Int, _ hash: Int64, _ complete: Bool) -> LeafVerdict {
      look(time, healthy, liveQuality(size), hash: hash, complete: complete)
    }
    XCTAssertEqual(cut(0, 249, 0, false).independentViews, 1)
    XCTAssertEqual(cut(1, 200, -1, false).independentViews, 1)
    // The whole leaf from the same spot differs from its piece in size and appearance alike.
    XCTAssertEqual(cut(2, 300, -1, true).independentViews, 1)
    XCTAssertEqual(cut(3, 249, 0, false).independentViews, 1)
    XCTAssertEqual(ledger.verdict.state, .seen)
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 2)
    XCTAssertEqual(cut(4, 240, 0, true).state, .healthy)
    let posed = EvidenceLedger()
    look(0, pose: livePose(0), in: posed, complete: false)
    look(1, pose: livePose(20), in: posed, complete: false)
    XCTAssertEqual(posed.verdict.independentViews, 2)
  }

  func testTheWholeLeafTakesThePlaceOfAPieceButNotOfASuspicion() {
    func verdict(_ piece: [String: Float], _ whole: [String: Float]) -> LeafVerdict {
      let ledger = EvidenceLedger()
      look(0, piece, hash: 0, in: ledger, complete: false)
      return look(1, whole, hash: 0, in: ledger)
    }
    let found = verdict(healthy, sick)
    XCTAssertEqual(found.independentViews, 1)
    XCTAssertEqual(found.state, .unsure)
    XCTAssertEqual(found.probabilities, sick)
    // The piece may have been a closer look.
    let kept = verdict(sick, healthy)
    XCTAssertEqual(kept.state, .unsure)
    XCTAssertEqual(kept.probabilities, sick)
  }

  func testAClippedPhotoIsNeverTheSecondViewWithoutAPose() {
    func second(firstWhole: Bool, posed: Bool = false) -> Int? {
      let ledger = EvidenceLedger()
      look(0, hash: 0, pose: posed ? livePose(0) : nil, in: ledger, complete: firstWhole)
      look(
        1, healthy, liveQuality(249), hash: -1, pose: posed ? livePose(40) : nil, in: ledger,
        complete: !firstWhole)
      return ledger.alternateMs
    }
    // Neither the piece that follows the whole leaf nor the one the whole leaf replaced.
    XCTAssertNil(second(firstWhole: true))
    XCTAssertNil(second(firstWhole: false))
    XCTAssertEqual(second(firstWhole: true, posed: true), 1)
  }

  func testAZoomStepAloneIsNotANewView() {
    look(0, healthy, liveQuality(200), hash: 0)
    ledger.zoom = 1.4
    look(1, healthy, liveQuality(280), hash: -1)
    XCTAssertEqual(ledger.verdict.independentViews, 1)
    look(2, healthy, liveQuality(350), hash: -1)
    XCTAssertEqual(ledger.verdict.independentViews, 2)
  }

  func testAWholePhotoAlwaysBeatsAClippedOneAndALargerOneBeatsASmallerOne() {
    look(0, healthy, liveQuality(448), isolated: true, complete: false)
    XCTAssertFalse(ledger.hasCompletePhoto)
    look(1, healthy, liveQuality(170))
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 1)
    XCTAssertTrue(ledger.hasCompletePhoto)
    look(2, healthy, liveQuality(448), isolated: true, complete: false)
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 1)
    look(3)
    look(4, healthy, liveQuality(448))
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 4)
  }

  func testTheSecondPhotoComesFromAnotherDirectionThanTheBestOne() {
    func side(_ time: Int, _ size: Int, _ azimuth: Float, stored: Bool = true) {
      look(time, healthy, liveQuality(size), pose: livePose(azimuth), stored: stored)
    }
    side(0, 300, 0)
    side(1, 280, 5)
    XCTAssertNil(ledger.alternateMs)
    side(2, 210, 40, stored: false)
    XCTAssertNil(ledger.alternateMs)
    side(3, 200, 40)
    XCTAssertEqual(ledger.alternateMs, 3)
    side(4, 180, 80)
    XCTAssertEqual(ledger.alternateMs, 3)
    // A better photo from the second direction takes the lead, and the old best one steps back.
    side(5, 400, 42)
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 5)
    XCTAssertEqual(ledger.alternateMs, 0)
    // A photo that could not be encoded replaces nothing.
    side(6, 440, 3, stored: false)
    XCTAssertEqual(ledger.verdict.bestTimestampMs, 5)
    ledger.evicted(5)
    XCTAssertNil(ledger.verdict.bestTimestampMs)
    XCTAssertNil(ledger.alternateMs)
  }

  func testEveryAcceptedObservationIsALookAndRejectedOnesAreNot() {
    look(10, abstained: true)
    XCTAssertEqual(ledger.looks, 0)
    look(20)
    look(30, healthy, liveQuality(blur: 1))
    look(40)
    XCTAssertEqual(ledger.looks, 2)
    XCTAssertEqual(ledger.firstAcceptedMs, 20)
    XCTAssertEqual(ledger.lastAcceptedMs, 40)
    XCTAssertEqual(ledger.verdict.independentViews, 1)
  }

  func testTheTrackTemperatureSoftensTheFusedProbabilities() throws {
    let votes: [String: Float] = ["healthy": 0.8, "pests": 0.2]
    let soft = look(0, votes, in: EvidenceLedger(temperature: 2)).probabilities
    // The square roots of 0.8 and 0.2, renormalized.
    XCTAssertEqual(try XCTUnwrap(soft["healthy"]), 2 / 3, accuracy: 0.0001)
    XCTAssertEqual(try XCTUnwrap(soft["pests"]), 1 / 3, accuracy: 0.0001)
    XCTAssertEqual(look(0, votes).probabilities, votes)
    let sure: [String: Float] = ["healthy": 0.99, "pests": 0.01]
    XCTAssertEqual(look(0, sure, in: EvidenceLedger()).state, .seen)
    XCTAssertEqual(look(0, sure, in: EvidenceLedger(temperature: 3)).state, .unsure)
  }

  func testLowerQualityGetsLessWeightAndDiseaseNeverTurnsRed() throws {
    look(0, healthy, liveQuality(160), hash: 0)
    let result = look(1, ["healthy": 0.05, "pests": 0.95], hash: -1)
    XCTAssertEqual(try XCTUnwrap(result.probabilities["pests"]), 0.65, accuracy: 0.0001)
    XCTAssertEqual(result.state, .unsure)
    XCTAssertEqual(result.bestTimestampMs, 1)
  }

  func testOnlyAcceptedConfirmationOfTheSelectedFrameCanTurnRed() {
    XCTAssertEqual(ledger.confirmServer(diseased: true, submittedTimestampMs: nil), LeafVerdict())
    look(0, sick, liveQuality(180), hash: 1)
    let local = look(1, sick, hash: 1)
    XCTAssertFalse(local.serverConfirmed)
    XCTAssertEqual(local.state, .unsure)
    XCTAssertEqual(ledger.confirmServer(diseased: true, submittedTimestampMs: 0), local)
    let revision = ledger.revision
    let confirmed = ledger.confirmServer(diseased: true, submittedTimestampMs: 1)
    XCTAssertGreaterThan(ledger.revision, revision)
    XCTAssertEqual(confirmed.state, .diseased)
    XCTAssertTrue(confirmed.serverConfirmed && confirmed.finished)
    XCTAssertEqual(look(2, hash: -1), confirmed)
    XCTAssertEqual(ledger.confirmServer(diseased: false, submittedTimestampMs: 1), confirmed)
  }

  func testAcceptedHealthyConfirmationSupersedesAnUncertainView() {
    look(0, sick)
    let confirmed = ledger.confirmServer(diseased: false, submittedTimestampMs: 0)
    XCTAssertEqual(confirmed.state, .healthy)
    XCTAssertTrue(confirmed.serverConfirmed)
    XCTAssertEqual(confirmed.probabilities, sick)
  }

  func testUncertainAfterFourViewsAndBoundedThere() {
    for time in 0..<12 { look(time, sick, pose: livePose(Float(time) * 20)) }
    XCTAssertEqual(ledger.verdict.independentViews, 4)
    XCTAssertTrue(ledger.verdict.finished)
    XCTAssertEqual(ledger.verdict.state, .unsure)
  }

  func testGreenOutlineHasHysteresisAndDropsOnDisagreement() {
    func state(_ i: Int, _ p: Float) -> LeafState {
      let votes = ["healthy": p, "pests": (1 - p) / 2, "leaf_spot": (1 - p) / 2]
      return look(i, votes, pose: livePose(Float(i) * 30)).state
    }
    XCTAssertEqual(state(0, 0.95), .seen)
    XCTAssertEqual(state(1, 0.95), .healthy)
    XCTAssertEqual(state(2, 0.65), .healthy)
    XCTAssertEqual(state(3, 0.01), .unsure)
  }

  func testASuspicionNeedsAClearerAnswerToGoThanToNeverCome() {
    func state(_ i: Int, _ p: Float) -> LeafState {
      let votes = ["healthy": p, "pests": (1 - p) / 2, "leaf_spot": (1 - p) / 2]
      return look(i, votes, pose: livePose(Float(i) * 30)).state
    }
    XCTAssertEqual(state(0, 0.6), .unsure)
    // 0.79 for healthy would do for a leaf without a suspicion.
    XCTAssertEqual(state(1, 0.98), .unsure)
    XCTAssertEqual(state(2, 0.98), .seen)
    let fresh = ["healthy": Float(0.79), "pests": 0.105, "leaf_spot": 0.105]
    XCTAssertEqual(look(0, fresh, in: EvidenceLedger()).state, .seen)
  }

  func testIgnoresRejectionsMalformedVectorsChangedHeadsAndLateCallbacks() {
    look(0, abstained: true)
    look(1, ["not_a_plant": 1])
    XCTAssertEqual(
      look(0, ["healthy": 0.4, "unknown": 0.6], in: EvidenceLedger()), LeafVerdict())
    look(2, ["pests": .nan])
    look(3, ["healthy": 0.9])
    look(4, healthy, liveQuality(159))
    look(5, healthy, liveQuality(blur: 49.99))
    look(6, healthy, liveQuality(light: 0.03))
    look(7, pose: livePose(.nan))
    XCTAssertEqual(ledger.verdict, LeafVerdict())
    let result = look(8, pose: livePose(0))
    look(7, pose: livePose(30))
    look(9, ["healthy": 1], pose: livePose(40))
    XCTAssertEqual(ledger.verdict, result)
  }
}
