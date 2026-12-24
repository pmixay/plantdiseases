import Foundation
import XCTest

@testable import PlantCore

/// Android's `ScanPlanTest`.
final class LivePlanTests: XCTestCase {
  private var plan = ScanPlan()
  private let spread = SampleSpread()
  private var bands = LeafBands()

  func testPeakUsesSimultaneousDetectionsAndAgesOut() {
    for time in 0..<15 { plan.update(time * 100, visible: 40, sampled: 0) }
    XCTAssertEqual(plan.estimate, 40)
    XCTAssertEqual(plan.target, 8)
    plan.update(4_399, visible: 1, sampled: 0)
    XCTAssertEqual(plan.estimate, 40)
    plan.update(4_400, visible: 5, sampled: 1)
    XCTAssertEqual(plan.estimate, 5)
    // A credited leaf keeps the sample through a close look at a few leaves.
    XCTAssertEqual(plan.type, .sample)
    XCTAssertEqual(plan.target, 8)
  }

  func testOneSpikeIsNotADensePlantButTwoDenseViewsWithinTheWindowAre() {
    plan.update(0, visible: 8, sampled: 0)
    plan.update(100, visible: 12, sampled: 0)
    XCTAssertEqual(plan.type, .leafByLeaf)
    XCTAssertEqual(plan.target, 12)
    plan.update(3_100, visible: 9, sampled: 0)
    XCTAssertEqual(plan.type, .leafByLeaf)
    plan.update(3_200, visible: 9, sampled: 0)
    XCTAssertEqual(plan.type, .sample)
    XCTAssertEqual(plan.target, 8)
  }

  func testASampleFollowsAPlantWithoutMoreLeavesAndGivesUpBelowTheExit() {
    plan.update(0, visible: 9, sampled: 0)
    plan.update(100, visible: 9, sampled: 0)
    plan.update(3_200, visible: 7, sampled: 1)
    XCTAssertEqual(plan.target, 7)
    plan.update(6_300, visible: 7, sampled: 8)
    XCTAssertEqual(plan.target, 8)
    var unconfirmed = ScanPlan()
    unconfirmed.update(0, visible: 9, sampled: 0)
    unconfirmed.update(100, visible: 9, sampled: 0)
    unconfirmed.update(3_100, visible: 7, sampled: 0)
    XCTAssertEqual(unconfirmed.type, .sample)
    unconfirmed.update(6_100, visible: 6, sampled: 0)
    XCTAssertEqual(unconfirmed.type, .leafByLeaf)
    XCTAssertEqual(unconfirmed.target, 6)
  }

  func testASkippedObjectLeavesTheGoalAtOnce() {
    plan.update(0, visible: 5, sampled: 0)
    plan.skipped()
    XCTAssertEqual(plan.target, 4)
    plan.update(100, visible: 4, sampled: 0)
    XCTAssertEqual(plan.target, 4)
    plan.update(200, visible: 5, sampled: 0)
    XCTAssertEqual(plan.target, 5)
  }

  private func track(
    _ id: Int, _ x: Float, _ y: Float, height: Float? = nil, stable: Bool = true
  ) -> LeafTrack {
    LeafTrack(
      id: id, box: Box(left: x, top: y, right: x + 0.1, bottom: y + 0.1), score: 1, lastSeenMs: 0,
      world: height.map { ArWorldPoint(x: 0, y: $0, z: 0) }, stableDepth: height != nil && stable)
  }

  private func regions(_ tracks: [LeafTrack], _ sector: Int? = nil) -> [Int: SampleRegion] {
    bands.update(tracks, 0, ar: sector != nil)
    return spread.regions(tracks, sector, bands)
  }

  private func region(_ band: Int?, _ sector: Int? = nil) -> SampleRegion {
    SampleRegion(band: band, sector: sector)
  }

  func testOffCentreThirdsAndTimeSpacingPreventOneBurstOrOneBandFinishing() throws {
    let tracks = [track(11, 0, 0.1), track(12, 0, 0.2), track(13, 0, 0.3)]
    let regions = regions(tracks)
    XCTAssertEqual(tracks.map { regions[$0.id]?.band }, [0, 1, 2])
    XCTAssertEqual(tracks.map { bands.of($0) }, [0, 1, 2])
    let upper = region(0)
    XCTAssertEqual(regions[11], upper)
    XCTAssertTrue(spread.credit(1, upper, 0))
    XCTAssertFalse(spread.credit(1, upper, 1))
    XCTAssertTrue(spread.credit(2, upper, 100))
    XCTAssertFalse(spread.credit(3, upper, 1_499))
    XCTAssertEqual(spread.available(1_500, nil), 1)
    for id in 3...4 { XCTAssertTrue(spread.credit(id, upper, id * 1_500)) }
    XCTAssertFalse(spread.credit(5, upper, 10_000))
    XCTAssertEqual(spread.size, 4)
    XCTAssertTrue(spread.credit(5, region(1), 10_000))
    XCTAssertEqual(spread.hint(nil), .showLower)
    for id in 6...8 { XCTAssertTrue(spread.credit(id, region(2), id * 2_000)) }
    XCTAssertFalse(spread.credit(9, region(2), 39_000))
    XCTAssertEqual(spread.size, 8)
    XCTAssertEqual(spread.hint(nil), .keepGoing)
    XCTAssertTrue(spread.contains(8))
  }

  func testAFullBandGivesWayWhenNoOtherBandHasAnUncheckedLeafInView() throws {
    let tracks = (1...6).map { track($0, Float($0) * 0.1, 0.1) } + [track(20, 0, 0.8)]
    let upper = try XCTUnwrap(regions(tracks)[1])
    for id in 1...4 { XCTAssertTrue(spread.credit(id, upper, id * 2_000)) }
    _ = regions(tracks)
    XCTAssertEqual(spread.remaining(upper), 0)
    XCTAssertTrue(spread.credit(20, try XCTUnwrap(regions(tracks)[20]), 20_000))
    _ = regions(tracks)
    XCTAssertEqual(spread.remaining(upper), 3)
    XCTAssertTrue(spread.credit(5, upper, 30_000))
  }

  func testAFlatRowUsesHorizontalRegionsAndGuidance() {
    let row = [track(1, 0.4, 0.3), track(2, 0.6, 0.3), track(3, 0.8, 0.3)]
    let regions = regions(row)
    XCTAssertEqual(row.map { regions[$0.id]?.band }, [0, 1, 2])
    // It is no height, so the result page must not call it upper or lower.
    XCTAssertNil(bands.of(row[0]))
    XCTAssertTrue(spread.credit(1, region(0), 0))
    XCTAssertTrue(spread.credit(2, region(1), 0))
    XCTAssertEqual(spread.hint(nil), .showRight)
    // The sample keeps its direction when leaves at other heights come into view.
    let others = [track(4, 0.8, 0.1), track(5, 0.4, 0.9)]
    let next = self.regions(others)
    XCTAssertEqual(others.map { next[$0.id]?.band }, [2, 0])
  }

  func testArUsesWorldHeightAndThreeAnglesFillTheSampleAcrossBothRings() throws {
    let tracks = [
      track(1, 0, 0.1, height: -0.5), track(2, 0, 0.2, height: 0), track(3, 0, 0.3, height: 0.5),
    ]
    let regions = regions(tracks, 12)
    XCTAssertEqual(tracks.map { regions[$0.id] }, [region(2, 12), region(1, 12), region(0, 12)])
    XCTAssertTrue(spread.credit(1, region(2, 12), 0))
    XCTAssertTrue(spread.credit(2, region(1, 12), 0))
    XCTAssertEqual(spread.hint(0), .showUpper)
    XCTAssertTrue(spread.credit(3, region(0, 12), 0))
    XCTAssertEqual(spread.hint(0), .moveAround)
    XCTAssertEqual(spread.hint(1), .keepGoing)
    XCTAssertFalse(spread.credit(4, region(0, 0), 10_000))
    let rest = [region(0, 1), region(1, 13), region(2, 1), region(0, 2), region(1, 14)]
    for (index, region) in rest.enumerated() {
      XCTAssertTrue(spread.credit(4 + index, region, 10_000))
    }
    XCTAssertEqual(spread.size, 8)
  }

  func testOneWrongDepthReadingCannotPutTheWholePlantIntoOneBand() {
    let heights: [Float] = [0.80, 0.85, 0.95, 1.05, 1.15]
    let plant = heights.enumerated().map { track($0.offset + 1, 0, 0, height: $0.element) }
    let floor = track(6, 0, 0, height: 0)
    let noise = track(7, 0, 0, height: -9, stable: false)
    bands.update(plant + [floor, noise], 0, ar: true)
    XCTAssertEqual(plant.map { bands.of($0) }, [2, 2, 1, 0, 0])
    XCTAssertNil(bands.of(track(8, 0, 0)))
  }

  func testHeightsOfLeavesThatLeftThePictureAreForgotten() {
    let plant = (1...5).map { track($0, 0, 0, height: 0.7 + Float($0) * 0.1) }
    let floor = (6...8).map { track($0, 0, 0, height: 0) }
    bands.update(plant + floor, 0, ar: true)
    bands.update(plant, 4_999, ar: true)
    XCTAssertEqual(bands.of(plant[0]), 0)
    bands.update(plant, 5_000, ar: true)
    XCTAssertEqual(bands.of(plant[0]), 2)
  }

  func testArWithoutDepthStillUsesTheCameraSector() {
    let found = regions([track(1, 0, 0)], 19)[1]
    XCTAssertEqual(found, region(nil, 19))
    XCTAssertEqual(found?.angle, 7)
    XCTAssertTrue(spread.credit(1, region(nil, 19), 0))
    XCTAssertEqual(spread.available(1, 7), 2)
  }
}

/// Android's `InspectionSlotsTest`.
final class LiveSlotsTests: XCTestCase {
  private let spread = SampleSpread()
  private let upper = SampleRegion(band: 0, sector: nil)
  private let lower = SampleRegion(band: 2, sector: nil)
  private let unsure = LeafVerdict(state: .unsure, independentViews: 1)

  private func track(_ id: Int, _ side: Float) -> LeafTrack {
    LeafTrack(
      id: id, box: Box(left: 0, top: 0, right: side, bottom: side), score: 1, lastSeenMs: 0)
  }
  private func small(_ id: Int) -> LeafTrack { track(id, 0.1) }
  private func large(_ id: Int) -> LeafTrack { track(id, 0.5) }

  private func ids(
    _ options: [InspectionOption], _ now: Int = 100, _ spread: SampleSpread? = nil, limit: Int = 2
  ) -> [Int] {
    InspectionSlots.choose(options, now, spread, nil, limit: limit).map(\.track.id)
  }

  func testCreditedLeavesDoNotReserveTheLastPlaceOrStarveUncheckedLeaves() {
    XCTAssertTrue(spread.credit(1, upper, 0))
    let fresh = InspectionOption(small(2), LeafVerdict(), region: upper)
    func choose(_ verdict: LeafVerdict, locked: Bool = false) -> [Int] {
      ids([InspectionOption(small(1), verdict, region: upper, locked: locked), fresh], 100, spread)
    }
    let seen = LeafVerdict(state: .seen, independentViews: 1)
    XCTAssertEqual(choose(seen), [2])
    XCTAssertEqual(choose(seen, locked: true), [1, 2])
    XCTAssertEqual(choose(unsure), [1, 2])
  }

  func testSlotsFavorFlagsThenMissingRegionsThenSizeAndSharpness() {
    func option(
      _ track: LeafTrack, _ region: SampleRegion, _ verdict: LeafVerdict = LeafVerdict(),
      blur: Double = 200, attempted: Int? = nil
    ) -> InspectionOption {
      InspectionOption(
        track, verdict, region: region, quality: liveQuality(blur: blur), attempted: attempted)
    }
    let rest = [
      option(large(2), upper), option(small(3), lower),
      option(large(4), lower, blur: 1, attempted: 0),
      option(large(5), lower, LeafVerdict(state: .healthy, independentViews: 2)),
    ]
    let choices = [option(small(1), upper)] + rest
    XCTAssertEqual(ids(choices, 100, spread), [2, 3])
    XCTAssertTrue(spread.credit(6, upper, 0))
    XCTAssertEqual(ids(choices, 100, spread), [3])
    let flagged = rest + [option(small(1), upper, unsure)]
    XCTAssertEqual(ids(flagged, 100, spread), [1])
    XCTAssertTrue(spread.credit(7, lower, 0))
    XCTAssertEqual(ids(flagged, 100, spread), [1])
    XCTAssertTrue(ids(choices, 100, spread).isEmpty)
  }

  func testLargeObjectsThatAquaAlwaysRefusesCannotStarveSmallerLeaves() {
    let tracks = [large(1), large(2), small(3), small(4), small(5)]
    var looks = [Int: [Int]]()
    for now in stride(from: 0, through: 1_000, by: 100) {
      let options = tracks.map { track in
        InspectionOption(
          track, LeafVerdict(), quality: looks[track.id] == nil ? nil : liveQuality(),
          attempted: looks[track.id]?.last, rejected: looks[track.id] != nil && track.id <= 2)
      }
      for id in ids(options, now) { looks[id, default: []].append(now) }
    }
    XCTAssertEqual(looks[1], [0])
    XCTAssertEqual(looks[2], [0])
    for id in 3...5 { XCTAssertGreaterThanOrEqual(looks[id]?.count ?? 0, 5) }
  }

  func testARefusedLookWaitsBehindTheOthersAndThenGetsAnother() {
    func refused(_ verdict: LeafVerdict = LeafVerdict(), rejected: Bool = true)
      -> InspectionOption
    {
      InspectionOption(
        large(2), verdict, quality: liveQuality(), attempted: 0, rejected: rejected)
    }
    let leaf = InspectionOption(small(1), LeafVerdict(), quality: liveQuality(), attempted: 500)
    XCTAssertEqual(ids([refused(), leaf], 599, limit: 1), [1])
    XCTAssertEqual(ids([refused(), leaf], 600), [1, 2])
    XCTAssertEqual(ids([refused(unsure), leaf], 599, limit: 1), [1])
    XCTAssertEqual(ids([refused(unsure), leaf], 600, limit: 1), [2])
    // A look that gave a vote needs no pause.
    XCTAssertEqual(ids([refused(unsure, rejected: false), leaf], 100, limit: 1), [2])
  }

  func testASecondViewOnlyTakesASparePlaceAtTheRetryPace() {
    let waiting = InspectionOption(small(1), LeafVerdict(), quality: liveQuality())
    let settled = InspectionOption(
      large(2), LeafVerdict(state: .healthy, independentViews: 2), quality: liveQuality(),
      attempted: 0, optional: true)
    XCTAssertEqual(ids([settled, waiting], 599), [1])
    XCTAssertEqual(ids([settled, waiting], 600), [1, 2])
    XCTAssertEqual(ids([settled, waiting], 600, limit: 1), [1])
    // Enough looks behind it: a suspicious leaf that only waits for time does not push the others
    // back.
    let ready = InspectionOption(
      large(2), unsure, quality: liveQuality(), attempted: 0, settled: false, optional: true)
    XCTAssertEqual(ids([ready, waiting], 599), [1])
  }

  func testTheSparePlaceGoesToTheOneThatWaitedLongest() {
    let settled = [300, 100, 200].enumerated().map {
      InspectionOption(
        large($0.offset + 1), LeafVerdict(state: .healthy, independentViews: 2),
        quality: liveQuality(), attempted: $0.element, optional: true)
    }
    XCTAssertEqual(ids(settled, 1_000), [2, 3])
  }

  /// Equal leaves are taken in the order of their IDs, as Kotlin's `maxWith` does.
  func testTheFirstOfEqualLeavesWins() {
    let equal = (1...6).map { InspectionOption(small($0), LeafVerdict()) }
    XCTAssertEqual(ids(equal, 100, limit: 3), [1, 2, 3])
  }
}
