import Foundation
import XCTest

@testable import PlantCore

/// Android's `LeafTrackerTest`.
final class LiveTrackerTests: XCTestCase {
  private let tracker = LeafTracker()

  private func leaf(_ left: Float, _ score: Float = 0.9) -> LeafDetection {
    LeafDetection(box: Box(left: left, top: 0.2, right: left + 0.25, bottom: 0.5), score: score)
  }

  private func small(_ left: Float, _ score: Float = 0.9) -> LeafDetection {
    LeafDetection(box: Box(left: left, top: 0.1, right: left + 0.1, bottom: 0.2), score: score)
  }

  private func ids(_ tracks: [LeafTrack]) -> [Int] { tracks.map(\.id) }

  func testPriorityAndOneToOneAssignment() {
    let original = tracker.update([leaf(0.10)], 0)
    let nearby = tracker.update([leaf(0.10, 0.4), leaf(0.15)], 100)
    XCTAssertEqual(ids(nearby), ids(original))
    XCTAssertEqual(nearby.first?.box, leaf(0.15).box)
    let pair = tracker.update([leaf(0.22), leaf(0.18)], 200)
    XCTAssertEqual(Set(ids(pair)).count, 2)
  }

  func testWeakBoxesCanKeepButCannotCreateATrack() {
    XCTAssertTrue(tracker.update([leaf(0.1, 0.2)], 0).isEmpty)
    let first = tracker.update([leaf(0.1)], 100)
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(ids(tracker.update([leaf(0.1, 0.2), leaf(0.6, 0.2)], 200)), ids(first))
    XCTAssertTrue(tracker.update([leaf(0.1, 0.1)], 300).isEmpty)
  }

  func testPredictsThroughCrossingAndIgnoresInputOrder() {
    let first = tracker.update([leaf(0.1), leaf(0.4)], 0)
    _ = tracker.update([leaf(0.3), leaf(0.2)], 100)
    let crossed = tracker.update([leaf(0.2), leaf(0.3)], 200)
    XCTAssertEqual(crossed.first { $0.box.left == 0.3 }?.id, first[0].id)
    XCTAssertEqual(crossed.first { $0.box.left == 0.2 }?.id, first[1].id)
  }

  func testShortOcclusionRetainsIdentityButNeverShowsGhosts() {
    let id = tracker.update([leaf(0.2)], 0)[0].id
    XCTAssertTrue(tracker.update([], 900).isEmpty)
    XCTAssertEqual(tracker.activeIds, [id])
    XCTAssertEqual(ids(tracker.update([leaf(0.2)], 999)), [id])
    _ = tracker.update([], 1_999)
    XCTAssertTrue(tracker.activeIds.isEmpty)
    XCTAssertNotEqual(ids(tracker.update([leaf(0.2)], 2_000)), [id])
  }

  func testPanBeyondOneBoxWidthCarriesAMissedLeafAcrossTwoSlowFrames() {
    func scene(_ offset: Float) -> [LeafDetection] {
      (0...3).map {
        let top = 0.1 + Float($0) * 0.15 + Float($0 * $0) * 0.024
        return LeafDetection(
          box: Box(left: 0.1 + offset, top: top, right: 0.18 + offset, bottom: top + 0.1),
          score: 0.95)
      }
    }
    let first = tracker.update(scene(0), 100)
    let moved = tracker.update(scene(0.14).dropFirst().reversed(), 500)
    XCTAssertEqual(ids(moved), ids(Array(first.dropFirst())))
    let next = tracker.update(scene(0.28).reversed(), 900)
    XCTAssertEqual(ids(next), ids(first))
    XCTAssertEqual(next.map(\.box), scene(0.28).map(\.box))
  }

  func testRecoveryNeedsOneCompatibleStrongNeighbourAndExpires() {
    let id = tracker.update([small(0.1)], 0)[0].id
    XCTAssertTrue(tracker.update([], 300).isEmpty)
    XCTAssertEqual(ids(tracker.update([small(0.18)], 600)), [id])
    tracker.reset()
    _ = tracker.update([small(0.1)], 0)
    _ = tracker.update([], 300)
    let ambiguous = tracker.update([small(0.02), small(0.18)], 600)
    XCTAssertEqual(ambiguous.count, 2)
    XCTAssertFalse(ids(ambiguous).contains(id))
    tracker.reset()
    _ = tracker.update([small(0.1)], 0)
    XCTAssertTrue(tracker.update([small(0.18, 0.4)], 600).isEmpty)
    XCTAssertEqual(ids(tracker.update([small(0.1)], 1_300, locked: id)), [id])
    XCTAssertNotEqual(ids(tracker.update([small(0.1)], 3_100, locked: id)), [id])
  }

  func testABoxBetweenTwoLeavesBelongsToNeither() {
    XCTAssertEqual(ids(tracker.update([small(0.30), small(0.46)], 0)), [1, 2])
    XCTAssertEqual(ids(tracker.update([small(0.38)], 100)), [3])
    let alone = LeafTracker()
    _ = alone.update([small(0.30)], 0)
    XCTAssertEqual(ids(alone.update([small(0.38)], 100)), [1])
  }

  func testAnExtendedLockNeedsStrongUniqueOverlapAndReleaseRestoresNormalExpiry() {
    let id = tracker.update([leaf(0.3)], 0)[0].id
    XCTAssertTrue(tracker.update([leaf(0.3, 0.4)], 1_000, locked: id).isEmpty)
    let pair = tracker.update([leaf(0.2), leaf(0.4)], 1_200, locked: id)
    XCTAssertFalse(ids(pair).contains(id))
    XCTAssertTrue(tracker.activeIds.contains(id))
    _ = tracker.update([], 1_201)
    XCTAssertFalse(tracker.activeIds.contains(id))
  }

  func testAStoppedPanCannotMoveTheLockOntoTheNextLeaf() {
    func scene(_ offset: Float) -> [LeafDetection] {
      [Float(0.125), 0.25].map {
        LeafDetection(
          box: Box(left: $0 + offset, top: 0.2, right: $0 + offset + 0.1, bottom: 0.4), score: 1)
      }
    }
    _ = tracker.update(scene(0), 0)
    let panned = tracker.update(scene(0.125), 100, locked: 1)
    let still = tracker.update(scene(0.125).reversed(), 200, locked: 1)
    XCTAssertEqual(ids(still), [1, 2])
    XCTAssertEqual(still.map(\.box), panned.map(\.box))
  }

  func testAnAlreadyMatchedNeighbourCannotBlockUniqueRecovery() {
    let first = tracker.update([small(0.1), small(0.25)], 0)
    _ = tracker.update([], 200)
    let next = tracker.update([small(0.25), small(0.175)], 400)
    XCTAssertEqual(ids(next), ids(first))
    XCTAssertEqual(next.first?.box, small(0.175).box)
  }

  func testAMissedLeafKeepsItsIdWhenAStillCameraFindsItsNeighbour() {
    func leaf(_ left: Float, _ top: Float) -> LeafDetection {
      LeafDetection(
        box: Box(left: left, top: top, right: left + 0.14, bottom: top + 0.2), score: 0.9)
    }
    let missed = leaf(0.10, 0.1)
    let others = [leaf(0.5, 0.1), leaf(0.1, 0.6), leaf(0.6, 0.65)]
    let first = tracker.update([missed] + others, 0)
    // Three leaves say that the picture stands still, so a box 0.11 away is another leaf.
    let neighbour = leaf(0.21, 0.1)
    let second = tracker.update([neighbour] + others, 100)
    XCTAssertEqual(second.first { $0.box == neighbour.box }?.id, 5)
    let third = tracker.update([missed, neighbour] + others, 200)
    XCTAssertEqual(third.first { $0.box == missed.box }?.id, first[0].id)
    XCTAssertEqual(third.first { $0.box == neighbour.box }?.id, 5)
  }

  func testAZoomStepKeepsEveryIdWhileTheBoxesGrow() {
    // Far from the centre a step moves each leaf by more than its own width.
    func scene(_ zoom: Float) -> [LeafDetection] {
      [
        Box(left: 0.16, top: 0.16, right: 0.24, bottom: 0.24),
        Box(left: 0.16, top: 0.76, right: 0.24, bottom: 0.84),
        Box(left: 0.76, top: 0.76, right: 0.84, bottom: 0.84),
      ].map { LeafDetection(box: $0.enlarged(zoom), score: 0.9) }
    }
    let first = tracker.update(scene(1), 0)
    tracker.rescale(1.4)
    let next = tracker.update(scene(1.4), 100)
    XCTAssertEqual(ids(next), ids(first))
    XCTAssertEqual(next.map(\.box), scene(1.4).map(\.box))
    tracker.rescale(.nan)
    tracker.rescale(0)
    XCTAssertEqual(ids(tracker.update(scene(1.4), 200)), ids(first))
  }

  func testInvalidBoxesScoresAndLateCallbacksCannotStartTracks() {
    let bad = [
      leaf(-0.1), leaf(0.9), leaf(.nan), leaf(0.2, .infinity),
      LeafDetection(box: Box(left: 0.5, top: 0.3, right: 0.4, bottom: 0.8), score: 1),
    ]
    XCTAssertTrue(tracker.update(bad, 200).isEmpty)
    XCTAssertTrue(tracker.update([leaf(0.1)], 100).isEmpty)
    XCTAssertTrue(tracker.activeIds.isEmpty)
  }

  /// Kotlin's `roundToInt`, which a pan to the left depends on.
  func testAHalfRoundsUpOnBothSidesOfZero() {
    XCTAssertEqual([-1.5, -0.5, 0.5, 1.5, 2.4].map { liveRound($0) }, [-1, 0, 1, 2, 2])
  }

  func testStableSortKeepsEqualElementsInTheirOrder() {
    let values = (0..<100).map { (key: $0 % 3, place: $0) }
    let sorted = values.stablySorted { $0.key > $1.key }
    XCTAssertEqual(sorted.map(\.key), sorted.map(\.key).sorted(by: >))
    for key in 0..<3 {
      let places = sorted.filter { $0.key == key }.map(\.place)
      XCTAssertEqual(places, places.sorted())
    }
  }
}
