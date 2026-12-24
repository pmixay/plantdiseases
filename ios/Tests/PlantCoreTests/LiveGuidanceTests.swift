import Foundation
import XCTest

@testable import PlantCore

/// Android's `GuidanceTest`.
final class LiveGuidanceTests: XCTestCase {
  private let sharp = liveQuality(160, blur: 50)
  private let pests: [String: Float] = ["healthy": 0.6, "pests": 0.4]

  private func verdict(
    _ probabilities: [String: Float]? = nil, _ state: LeafState = .unsure, views: Int = 1
  ) -> LeafVerdict {
    LeafVerdict(state: state, independentViews: views, probabilities: probabilities ?? pests)
  }

  func testPreviewAndCropShareLightingBoundaries() {
    XCTAssertEqual(Guidance.lightingHint(44 / 255), .moreLight)
    XCTAssertNil(Guidance.lightingHint(45 / 255))
    XCTAssertNil(Guidance.lightingHint(225 / 255))
    XCTAssertEqual(Guidance.lightingHint(226 / 255), .reduceGlare)
    XCTAssertEqual(Guidance.lightingHint(.nan), .moreLight)
    for luma in 0...255 {
      let exposure = Float(luma) / 255
      XCTAssertEqual(
        Guidance.lightingHint(exposure) == nil, liveQuality(light: exposure).usable)
    }
  }

  func testQualityProblemsComeBeforeQuestions() {
    XCTAssertEqual(Guidance.hint(0), .findLeaves)
    XCTAssertEqual(Guidance.hint(0, liveQuality(light: 0.01)), .moreLight)
    XCTAssertEqual(Guidance.hint(1, liveQuality(light: 0.99)), .reduceGlare)
    XCTAssertEqual(Guidance.hint(1, liveQuality(159), verdict()), .closer)
    XCTAssertEqual(Guidance.hint(1, liveQuality(blur: 49.999), verdict()), .holdStill)
    XCTAssertEqual(Guidance.hint(1, liveQuality(blur: .nan)), .holdStill)
    XCTAssertEqual(Guidance.hint(1, sharp), .keepGoing)
  }

  func testABriefHoldOnOneViewDoesNotReplaceFurtherAngleGuidance() {
    let spots: [String: Float] = ["healthy": 0.6, "leaf_spot": 0.4]
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(spots)), .holdLeaf)
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(spots), sinceFirstViewMs: 1_200), .keepGoing)
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(spots, views: 2)), .keepGoing)
    XCTAssertEqual(Guidance.hint(1, liveQuality(159), verdict(spots)), .closer)
  }

  func testQuestionsDependOnTopTwoClassesAndUnfinishedUncertainty() {
    let scorch: [String: Float] = [
      "nutrient_deficiency": 0.4, "leaf_scorch_underwatering": 0.5, "pests": 0.1,
    ]
    let viral: [String: Float] = ["healthy": 0.4, "viral_disease": 0.6]
    XCTAssertEqual(Guidance.hint(1, sharp, verdict()), .showUnderside)
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(scorch)), .showOlderLeaves)
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(viral)), .showNewestLeaves)
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(views: 4)), .keepGoing)
    XCTAssertEqual(Guidance.hint(1, sharp, verdict(nil, .seen)), .keepGoing)
  }

  /// Android keeps equal classes in the order of the model's list, which is the alphabet.
  func testEqualClassesAreTakenInTheirOrder() {
    XCTAssertEqual(Diagnosis.labels, Diagnosis.labels.sorted())
    let even: [String: Float] = ["viral_disease": 0.25, "pests": 0.25, "healthy": 0.5]
    for _ in 0..<5 { XCTAssertEqual(Guidance.hint(1, sharp, verdict(even)), .showUnderside) }
  }

  func testOnlySuspicionAndServerConfirmedDiseaseAreFlags() {
    XCTAssertTrue(verdict().flagged)
    XCTAssertTrue(LeafVerdict(state: .diseased, serverConfirmed: true).flagged)
    XCTAssertFalse(verdict(nil, .seen).flagged)
    XCTAssertFalse(verdict(nil, .healthy).flagged)
  }

  func testProgressCountsSettledLeavesAndFillsOnlyWhenThePassIsCovered() {
    func progress(_ done: Int, _ target: Int, _ angles: Int?, _ covered: Bool) -> Float {
      Guidance.progress(finishedLeaves: done, target: target, angles: angles, covered: covered)
    }
    XCTAssertEqual(progress(0, 0, nil, false), 0)
    XCTAssertEqual(progress(4, 8, nil, false), 0.5, accuracy: 0.001)
    XCTAssertEqual(progress(8, 8, nil, false), 0.99, accuracy: 0.001)
    XCTAssertEqual(progress(9, 8, nil, true), 1)
    XCTAssertEqual(progress(8, 8, 1, false), 1 / 3, accuracy: 0.001)
    XCTAssertEqual(progress(8, 8, 3, true), 1)
  }

  func testTheVoteAndThePhotoGrowWithSizeUpToTheirOwnLimits() {
    XCTAssertEqual(liveQuality(320).weight, liveQuality(448).weight)
    XCTAssertGreaterThan(liveQuality(448).photoRank, liveQuality(320).photoRank)
    XCTAssertEqual(liveQuality(448).photoRank, liveQuality(900).photoRank)
    XCTAssertEqual(liveQuality(159).photoRank, 0)
    // Half the floor's square root and a light 0.1 off the middle.
    XCTAssertEqual(liveQuality(160, blur: 50, light: 0.6).weight, 0.225, accuracy: 0.0001)
  }

  func testAHintStaysLongEnoughToReadUnlessTheNextOneIsAboutLight() {
    var pace = HintPace()
    XCTAssertEqual(pace.next(.closer, 0), .closer)
    XCTAssertEqual(pace.next(.keepGoing, 899), .closer)
    XCTAssertEqual(pace.next(.moreLight, 899), .moreLight)
    XCTAssertEqual(pace.next(.closer, 1_000), .moreLight)
    XCTAssertEqual(pace.next(.closer, 1_799), .closer)
    // A hint that keeps coming back does not restart its own time.
    XCTAssertEqual(pace.next(.closer, 2_600), .closer)
    XCTAssertEqual(pace.next(.keepGoing, 2_700), .keepGoing)
  }

  func testTheHintsAreAndroids() throws {
    let kotlin = try LiveSources.kotlin("Guidance")
    let body = try XCTUnwrap(
      kotlin.components(separatedBy: "enum class Hint {").last?.components(separatedBy: "}").first)
    let names = body.split(whereSeparator: { ", \n".contains($0) }).map(String.init)
    XCTAssertEqual(Hint.allCases.map(\.rawValue), names)
  }
}
