import Foundation
import XCTest

@testable import PlantCore

/// Android's `AutoZoomTest` and the metering case of `LeafTilesTest`.
final class LiveZoomTests: XCTestCase {
  private var zoom = AutoZoom()
  private let small = [
    LeafSize(box: Box(left: 0.4, top: 0.4, right: 0.5, bottom: 0.5), shortSidePx: 159)
  ]
  private let fine = [
    LeafSize(box: Box(left: 0.3, top: 0.3, right: 0.6, bottom: 0.6), shortSidePx: 160)
  ]
  private let huge = [
    LeafSize(box: Box(left: 0.05, top: 0.3, right: 0.95, bottom: 0.6), shortSidePx: 400)
  ]

  /// The new ratio in hundredths, or nil.
  private func step(_ now: Int, _ leaves: [LeafSize], _ ratio: Float = 1, pinched: Bool = false)
    -> Int?
  {
    zoom.update(now, leaves, ratio: ratio, pinched: pinched).map { liveRound($0 * 100) }
  }

  func testLeavesThatStayTooSmallTakeOneStepUpToTheLimit() {
    XCTAssertNil(step(0, small))
    XCTAssertNil(step(1_199, small))
    XCTAssertEqual(step(1_200, small), 140)
    XCTAssertNil(step(1_300, small, 1.4))
    XCTAssertNil(step(2_499, small, 1.4))
    XCTAssertEqual(step(2_500, small, 1.4), 196)
    XCTAssertNil(step(2_600, small, 1.96))
    XCTAssertEqual(step(3_800, small, 1.96), 250)
    XCTAssertNil(step(3_900, small, 2.5))
    XCTAssertNil(step(9_000, small, 2.5))
  }

  func testOneLeafOfTheRightSizeOrNoLeafAtAllKeepsTheZoom() {
    XCTAssertNil(step(0, small))
    XCTAssertNil(step(600, small + fine))
    XCTAssertNil(step(1_300, small))
    XCTAssertNil(step(2_499, small))
    XCTAssertNil(step(2_500, []))
    XCTAssertNil(step(9_000, []))
  }

  func testAStepThatLosesTheLeavesOrFillsTheFrameIsTakenBack() {
    XCTAssertNil(step(0, small))
    XCTAssertEqual(step(1_200, small), 140)
    XCTAssertNil(step(1_300, [], 1.4))
    XCTAssertNil(step(2_799, [], 1.4))
    XCTAssertEqual(step(2_800, [], 1.4), 100)
    // Now at the start again: lost leaves cannot zoom out any further.
    XCTAssertNil(step(2_900, []))
    XCTAssertNil(step(9_000, []))
    XCTAssertNil(step(9_100, small))
    XCTAssertEqual(step(10_300, small), 140)
    XCTAssertEqual(step(10_400, huge, 1.4), 100)
  }

  func testAPassChangesTheZoomAtMostFourTimes() {
    for now in [0, 2_000] {
      XCTAssertNil(step(now, small))
      XCTAssertEqual(step(now + 1_200, small), 140)
      XCTAssertEqual(step(now + 1_300, huge, 1.4), 100)
    }
    XCTAssertNil(step(4_000, small))
    XCTAssertNil(step(9_000, small))
  }

  func testTheWayBackOutStaysOpenAfterTheLastChange() {
    for leaves in [[], huge] {
      var camera = AutoZoom()
      var ratio: Float = 1
      func watch(_ seen: [LeafSize], _ from: Int, _ to: Int) {
        for now in stride(from: from, through: to, by: 100) {
          ratio = camera.update(now, seen, ratio: ratio, pinched: false) ?? ratio
        }
      }
      watch(small, 0, 4_000)
      XCTAssertEqual(ratio, 2.5, accuracy: 0.001)
      watch(leaves, 4_100, 10_000)
      XCTAssertEqual(ratio, 1, accuracy: 0.001)
      // More than four changes are behind it, so there is no other step in.
      watch(small, 10_100, 20_000)
      XCTAssertEqual(ratio, 1, accuracy: 0.001)
    }
  }

  func testAPinchLeavesTheZoomToTheUserForTheRestOfThePass() {
    XCTAssertNil(step(0, small))
    XCTAssertNil(step(1_200, small, pinched: true))
    XCTAssertNil(step(1_300, small))
    XCTAssertNil(step(9_000, small))
  }

  func testTheCameraMayAllowLessThanTheLimit() {
    zoom = AutoZoom(maxRatio: 1.2)
    XCTAssertNil(step(0, small))
    XCTAssertEqual(step(1_200, small), 120)
    XCTAssertNil(step(1_300, small, 1.2))
    XCTAssertNil(step(9_000, small, 1.2))
  }

  func testSizesAreInCameraPixelsAndLeaveOutLargeObjectsThatAreNoLeaves() {
    let far = Box(left: 0.1, top: 0.1, right: 0.2, bottom: 0.15)
    let pot = Box(left: 0.4, top: 0.4, right: 0.8, bottom: 0.9)
    func leaf(_ id: Int, _ box: Box, skipped: Bool = true) -> VisibleLeaf {
      VisibleLeaf(id: id, box: box, state: .scanning, skipped: skipped)
    }
    let sizes = AutoZoom.sizes([leaf(1, far), leaf(2, pot)], 1_080, 1_440)
    XCTAssertEqual(sizes.map(\.box), [far])
    XCTAssertTrue((71...73).contains(sizes[0].shortSidePx))
    XCTAssertEqual(
      AutoZoom.sizes([leaf(1, far), leaf(2, pot, skipped: false)], 1_080, 1_440).count, 2)
  }

  func testLargestLeafGetsPeriodicMeteringButTapsTakePriority() {
    var meter = LeafMetering()
    let square = Box(left: 0, top: 0, right: 1, bottom: 1)
    let half = Box(left: 0, top: 0, right: 0.5, bottom: 1)
    let large = VisibleLeaf(id: 1, box: square, state: .scanning)
    let small = VisibleLeaf(id: 2, box: half, state: .scanning)
    XCTAssertNil(meter.target([], 0))
    XCTAssertEqual(meter.target([small, large], 0), square)
    XCTAssertNil(meter.target([small], 3_999))
    XCTAssertNil(meter.target([small, large], 4_000))
    XCTAssertEqual(meter.target([small, large], 8_000), square)
    meter.tapped(9_000)
    XCTAssertNil(meter.target([small, large], 13_999))
    XCTAssertEqual(meter.target([small], 14_000), half)
    var other = LeafMetering()
    let tapped = VisibleLeaf(id: 2, box: half, state: .scanning, locked: true)
    XCTAssertEqual(other.target([large, tapped], 0), half)
  }
}
