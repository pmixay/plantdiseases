import Foundation
import XCTest

@testable import PlantCore

extension ArDepthSnapshot {
  /// A camera at (`x`, 0, 0) that looks along -z at a wall `metres` away.
  static func flat(_ metres: Float = 1, x: Float = 0, rotation: Int = 0) -> ArDepthSnapshot {
    of(x: x, rotation: rotation) { _, _ in metres }
  }

  static func of(x: Float = 0, rotation: Int = 0, metres: (Int, Int) -> Float)
    -> ArDepthSnapshot
  {
    ArDepthSnapshot(
      width: 100, height: 100, cameraToWorld: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, 0, 0, 1],
      intrinsics: [1, 1, 0.5, 0.5], rotation: rotation, metres: metres)!
  }
}

/// Android's `ArDepthSnapshotTest`, `ArCoverageTest`, `ArScanGuideTest` and `ArAutoAnchorTest`.
final class LiveSpaceTests: XCTestCase {
  private let centre = Box(left: 0.4, top: 0.4, right: 0.6, bottom: 0.6)
  private let left = Box(left: 0.1, top: 0.4, right: 0.3, bottom: 0.6)
  private let origin = ArPlantAnchor(point: ArWorldPoint(x: 0, y: 0, z: 0))

  private func leaf(_ box: Box, _ score: Float = 0.95) -> LeafDetection {
    LeafDetection(box: box, score: score)
  }

  private func point(_ x: Float, _ y: Float, _ z: Float) -> ArWorldPoint {
    ArWorldPoint(x: x, y: y, z: z)
  }

  func testProjectionsRoundTripThroughEveryRotationAndUseNegativeZ() throws {
    for rotation in [0, 90, 180, 270] {
      let camera = ArDepthSnapshot.flat(rotation: rotation)
      let point = try XCTUnwrap(camera.position(left))
      XCTAssertEqual(point.z, -1, accuracy: 0.001)
      XCTAssertTrue(camera.reprojectsInside(point, left))
      XCTAssertFalse(camera.reprojectsInside(point, centre))
      var behind = point
      behind.z = 1
      XCTAssertFalse(camera.reprojectsInside(behind, left))
      let place = try XCTUnwrap(camera.project(point))
      XCTAssertEqual(place.x, 0.2, accuracy: 0.001)
      XCTAssertEqual(place.y, 0.5, accuracy: 0.001)
      XCTAssertNil(camera.project(behind))
    }
  }

  func testAnUprightPortraitImageReadsTheDepthOfItsOwnPlace() throws {
    // A wall that comes closer to the right of the landscape sensor, which is the bottom of the
    // portrait image.
    let camera = ArDepthSnapshot.of(rotation: 90) { x, _ in x < 50 ? 1 : 0.5 }
    let top = Box(left: 0.4, top: 0.1, right: 0.6, bottom: 0.3)
    let bottom = Box(left: 0.4, top: 0.7, right: 0.6, bottom: 0.9)
    XCTAssertEqual(try XCTUnwrap(camera.position(top)).z, -1, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(camera.position(bottom)).z, -0.5, accuracy: 0.001)
  }

  func testAViewFromAboveCarriesItsElevation() throws {
    let beside = try XCTUnwrap(ArDepthSnapshot.flat(x: 0.3).relativePose(point(0, 0, -0.4)))
    XCTAssertEqual(beside.elevationDegrees, 0, accuracy: 0.01)
    XCTAssertEqual(beside.distanceMeters, 0.5, accuracy: 0.001)
    let above = try XCTUnwrap(ArDepthSnapshot.flat().relativePose(point(0, -0.4, -0.4)))
    XCTAssertEqual(above.elevationDegrees, 45, accuracy: 0.01)
    XCTAssertTrue(above.leafRelative)
  }

  func testMixedAndMissingDepthCannotSeedALocation() {
    XCTAssertNil(ArDepthSnapshot.of { x, _ in x < 49 ? 0.9 : 1.4 }.position(centre))
    for metres: Float in [0, .nan, .infinity, -1, 0.19, 3.1, 65.5] {
      XCTAssertNil(ArDepthSnapshot.flat(metres).position(centre), "\(metres)")
    }
  }

  func testABrokenCalibrationGivesNoSnapshot() {
    let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    func snapshot(_ intrinsics: [Float], width: Int = 100, pose: [Float]) -> ArDepthSnapshot? {
      ArDepthSnapshot(
        width: width, height: 100, cameraToWorld: pose, intrinsics: intrinsics, rotation: 90
      ) { _, _ in 1 }
    }
    XCTAssertNotNil(snapshot([1, 1, 0.5, 0.5], pose: identity))
    XCTAssertNil(snapshot([0, 1, 0.5, 0.5], pose: identity))
    XCTAssertNil(snapshot([1, .nan, 0.5, 0.5], pose: identity))
    XCTAssertNil(snapshot([1, 1, 0.5, 0.5], width: 0, pose: identity))
    XCTAssertNil(snapshot([1, 1, 0.5, 0.5], pose: [1]))
  }

  func testASecondReadingAtTheSamePlaceMakesTheLocationStable() {
    let tracker = LeafTracker()
    func stable(_ time: Int, _ metres: Float = 1) -> [Bool] {
      tracker.update([leaf(centre)], time, depth: .flat(metres)).map(\.stableDepth)
    }
    XCTAssertEqual(stable(0), [false])
    XCTAssertEqual(stable(100), [true])
    XCTAssertEqual(stable(200, 1.03), [false])
  }

  func testALeafFarBehindIsAnotherOneInTheSamePlaceOfThePicture() {
    let tracker = LeafTracker()
    XCTAssertEqual(tracker.update([leaf(centre)], 0, depth: .flat()).map(\.id), [1])
    XCTAssertEqual(tracker.update([leaf(centre)], 100, depth: .flat(1.5)).map(\.id), [2])
  }

  private func stableTrack() -> LeafTracker {
    let tracker = LeafTracker()
    _ = tracker.update([leaf(centre)], 0, depth: .flat())
    _ = tracker.update([leaf(centre)], 100, depth: .flat())
    XCTAssertTrue(tracker.update([], 1_500, depth: .flat()).isEmpty)
    return tracker
  }

  func testTwoDepthObservationsRecoverTheSameIdAfterCameraMotionAndOcclusion() throws {
    let again = stableTrack().update([leaf(left, 0.9)], 2_000, depth: .flat(x: 0.3))
    XCTAssertEqual(again.map(\.id), [1])
    XCTAssertLessThan(try XCTUnwrap(again[0].world).distance(to: point(0, 0, -1)), 0.001)
  }

  func testARescanDoesNotPredictAnotherJumpWhenDepthDropsOut() {
    let tracker = stableTrack()
    let seen = leaf(Box(left: 0.14, top: 0.4, right: 0.26, bottom: 0.6), 0.9)
    _ = tracker.update([seen], 1_600, depth: .flat(x: 0.3))
    let neighbour = leaf(seen.box.shifted(-0.05, 0), 0.9)
    let pair = tracker.update([neighbour, seen], 1_850)
    XCTAssertEqual(pair.first { $0.id == 1 }?.box, seen.box)
  }

  func testLostDepthExpiredOrAmbiguousTracksCannotBeReused() {
    func ids(_ detections: [LeafDetection], _ time: Int, _ depth: ArDepthSnapshot?) -> [Int] {
      stableTrack().update(detections, time, depth: depth).map(\.id)
    }
    XCTAssertEqual(ids([leaf(centre)], 2_000, nil), [2])
    XCTAssertEqual(ids([leaf(centre)], 5_100, .flat()), [2])
    XCTAssertEqual(ids([leaf(centre)], 2_000, .flat(x: 0.3)), [2])
    XCTAssertEqual(ids([leaf(centre, 0.3)], 2_000, .flat()), [])
    var close = centre
    close.left = 0.41
    XCTAssertFalse(ids([leaf(centre), leaf(close)], 2_000, .flat()).contains(1))
  }

  func testChangingPoseReferenceAloneDoesNotCreateAnotherVote() {
    let ledger = EvidenceLedger()
    let votes: [String: Float] = ["healthy": 0.95, "pests": 0.05]
    var relative = livePose(55, 1.5)
    relative.leafRelative = true
    for (time, pose) in [livePose(1), relative].enumerated() {
      ledger.observe(time, votes, liveQuality(300), abstained: false, embeddingHash: 1, pose: pose)
    }
    XCTAssertEqual(ledger.looks, 2)
    XCTAssertEqual(ledger.verdict.independentViews, 1)
  }

  func testSectorsUseFrontZeroAndWrapAtFullTurn() {
    let grid = ArCoverageGrid()
    let front = grid.sector(origin, point(0, 0, -1))
    let right = grid.sector(origin, point(1, 0, 0))
    XCTAssertEqual(front?.azimuthIndex, 0)
    XCTAssertEqual(right?.azimuthIndex, 3)
    XCTAssertEqual(front?.heightBand, right?.heightBand)
  }

  func testObservationsTrackCoverageAndRejectInvalidRange() {
    var grid = ArCoverageGrid(azimuthSectors: 4)
    XCTAssertNotNil(grid.observe(origin, point(0, 0, -1)))
    XCTAssertEqual(grid.coverageFraction, 0.125, accuracy: 0.0001)
    for bad in [point(0, 0, -0.01), point(0, 2, -1), point(0, -2, -1), point(.nan, 0, 0)] {
      XCTAssertNil(grid.observe(origin, bad))
    }
    XCTAssertEqual(grid.coveredSectors.count, 1)
    XCTAssertEqual(grid.totalSectors, 8)
  }

  func testNextUncoveredPrefersCurrentHeadingAndHeight() {
    var grid = ArCoverageGrid(azimuthSectors: 4)
    grid.observe(origin, point(0, 0, -1))
    let next = grid.nextUncovered(azimuthDegrees: 135, heightBand: 0)
    XCTAssertEqual(next?.azimuthIndex, 1)
    XCTAssertEqual(next?.heightBand, 0)
  }

  func testRelativePoseReportsStableAngleDistanceAndElevation() throws {
    let pose = try XCTUnwrap(ArCoverageGrid.relativePose(origin, point(1, 1, -1)))
    XCTAssertEqual(pose.azimuthDegrees, 45, accuracy: 0.0001)
    XCTAssertEqual(pose.elevationDegrees, 35.264, accuracy: 0.01)
    XCTAssertEqual(pose.distanceMeters, 1.732, accuracy: 0.001)
    XCTAssertTrue(pose.finite)
    XCTAssertNil(ArCoverageGrid.relativePose(origin, point(0, 0, 0)))
  }

  private func camera(_ degrees: Double, high: Bool = true) -> ArWorldPoint {
    let angle = degrees / 180 * .pi
    return point(Float(sin(angle)), high ? 0.1 : -0.1, Float(-cos(angle)))
  }

  func testOnlyTrackedFramesWithLeavesCount() throws {
    var guide = ArScanGuide()
    let here = camera(10)
    XCTAssertNil(guide.pose(nil, here))
    XCTAssertEqual(guide.observe(nil, here, visible: true).direction, .find)
    XCTAssertEqual(guide.observe(nil, nil, visible: true).direction, .find)
    XCTAssertEqual(guide.observe(origin, here, visible: false).direction, .find)
    XCTAssertEqual(guide.observe(nil, nil, visible: true).direction, .tracking)
    XCTAssertEqual(guide.observe(nil, here, visible: true).direction, .tracking)
    XCTAssertEqual(guide.observe(origin, origin.point, visible: true).direction, .range)
    XCTAssertTrue(guide.observe(origin, nil, visible: true).covered.isEmpty)
    XCTAssertNil(guide.pose(origin, origin.point))
    let pose = try XCTUnwrap(guide.pose(origin, here))
    XCTAssertEqual(pose.azimuthDegrees, 10, accuracy: 0.001)
    XCTAssertEqual(pose.elevationDegrees, 5.7, accuracy: 0.1)
    XCTAssertEqual(pose.cameraSector, ArCoverageGrid.defaultAzimuthSectors)
    XCTAssertEqual(guide.observe(origin, here, visible: true).current, pose.cameraSector)
    for _ in 0..<30 {
      XCTAssertEqual(guide.observe(origin, here, visible: true).covered.count, 1)
    }
  }

  func testTheRingFillsSectorBySectorAndHasNoTargetAfterAFullWalk() {
    var guide = ArScanGuide()
    for step in 0..<24 {
      let here = camera(Double(step % 12) * 30 + 15, high: step < 12)
      let progress = guide.observe(origin, here, visible: true)
      XCTAssertEqual(progress.covered.count, step + 1)
      XCTAssertEqual(progress.total, 24)
      if step == 23 {
        XCTAssertEqual(progress.direction, .covered)
        XCTAssertNil(progress.target)
      } else {
        XCTAssertFalse(progress.covered.contains(progress.target ?? -1))
      }
    }
  }

  func testNearestDirectionWrapsAcrossNorth() {
    var guide = ArScanGuide()
    XCTAssertEqual(guide.observe(origin, camera(1), visible: true).direction, .right)
    var other = ArScanGuide()
    XCTAssertEqual(other.observe(origin, camera(359), visible: true).direction, .left)
  }

  private let spread = [
    Box(left: 0, top: 0, right: 0.2, bottom: 0.2),
    Box(left: 0.4, top: 0.5, right: 0.6, bottom: 0.7),
    Box(left: 0.8, top: 0.8, right: 1, bottom: 1),
  ]

  func testAimsAtTheLeafInTheMiddleAndThenAtTheFrameCentre() throws {
    var anchor = ArAutoAnchor()
    func aim(_ now: Int) -> AnchorPoint? {
      anchor.point(now, tracking: true, anchored: false, leaves: spread)
    }
    let first = try XCTUnwrap(aim(0))
    XCTAssertEqual(first.x, 0.5, accuracy: 0.001)
    XCTAssertEqual(first.y, 0.6, accuracy: 0.001)
    XCTAssertNil(aim(499))
    XCTAssertEqual(aim(500), AnchorPoint(x: 0.5, y: 0.5))
    XCTAssertEqual(aim(1_000), first)
  }

  func testWaitsForTrackingAndALeafAndStopsOnceAnchored() {
    var anchor = ArAutoAnchor()
    XCTAssertNil(anchor.point(0, tracking: false, anchored: false, leaves: spread))
    XCTAssertNil(anchor.point(0, tracking: true, anchored: false, leaves: []))
    let first = anchor.point(0, tracking: true, anchored: false, leaves: spread)
    XCTAssertNotNil(first)
    XCTAssertNil(anchor.point(600, tracking: true, anchored: true, leaves: spread))
    // A lost anchor is searched for again, at the leaves first.
    XCTAssertEqual(anchor.point(700, tracking: true, anchored: false, leaves: spread), first)
  }
}
