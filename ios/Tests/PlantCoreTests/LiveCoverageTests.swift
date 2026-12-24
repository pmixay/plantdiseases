import Foundation
import XCTest

@testable import PlantCore

/// Android's `LiveCoverageTest`: the pass is sent by itself exactly when this names a reason.
final class LiveCoverageTests: XCTestCase {
  private struct End: Equatable {
    let reason: EndReason
    let time: Int

    init(_ reason: EndReason, _ time: Int) {
      self.reason = reason
      self.time = time
    }
  }

  private var coverage = LiveCoverage()

  private func leaf(_ id: Int = 1, settled: Bool = true, skipped: Bool = false) -> VisibleLeaf {
    VisibleLeaf(
      id: id, box: Box(left: 0.1, top: 0.1, right: 0.6, bottom: 0.6), state: .seen,
      settled: settled, skipped: skipped)
  }

  private func covered(_ change: (inout LivePassFrame) -> Void = { _ in }) -> LivePassFrame {
    var frame = LivePassFrame(
      leaves: [leaf()], hint: .keepGoing, target: 1, finishedLeaves: 1, photos: 1)
    change(&frame)
    return frame
  }

  private func waiting(_ change: (inout LivePassFrame) -> Void = { _ in }) -> LivePassFrame {
    var frame = LivePassFrame(
      leaves: [leaf(), leaf(2, settled: false)], hint: .keepGoing, target: 4, finishedLeaves: 1,
      photos: 3)
    change(&frame)
    return frame
  }

  /// One update every 200 ms, up to and including `to`. The first reason and its time.
  private func run(
    _ coverage: inout LiveCoverage, _ frame: LivePassFrame, _ to: Int, from: Int = 0,
    blocked: Bool = false, progress: (Int) -> Int = { _ in 1 }
  ) -> End? {
    for time in stride(from: from, through: to, by: 200) {
      if let reason = coverage.update(time, frame, progress: progress(time), blocked: blocked) {
        return End(reason, time)
      }
    }
    return nil
  }

  private func fresh(
    _ frame: LivePassFrame, _ to: Int, progress: (Int) -> Int = { _ in 1 }
  ) -> End? {
    var coverage = LiveCoverage()
    return run(&coverage, frame, to, progress: progress)
  }

  func testTheWorkerStopsAtTheLastFrameEvenBeforeTheScreenReceivesIt() {
    let gate = LiveFrameGate()
    XCTAssertTrue(gate.ready(0))
    gate.recorded(100, headroom: nil, waiting())
    XCTAssertFalse(gate.ready(165))
    XCTAssertTrue(gate.ready(166))
    gate.recorded(200, headroom: 1, nil)
    XCTAssertFalse(gate.ready(399))
    XCTAssertTrue(gate.ready(400))
    gate.recorded(400, headroom: nil, waiting { $0.endReason = .idle })
    XCTAssertFalse(gate.ready(50_000))
    let stopped = LiveFrameGate()
    stopped.stop()
    XCTAssertFalse(stopped.ready(50_000))
  }

  func testTheGoalNeedsEveryLeafSettledAndNoOpenFlag() {
    XCTAssertTrue(covered().covered)
    XCTAssertFalse(covered { $0.target = 2 }.covered)
    XCTAssertFalse(covered { $0.flagged = 1 }.covered)
    XCTAssertFalse(covered { $0.leaves = [] }.covered)
    let busy = [leaf(), leaf(2, settled: false)]
    XCTAssertFalse(covered { $0.leaves = busy }.covered)
    XCTAssertTrue(
      covered { $0.leaves = [self.leaf(), self.leaf(2, settled: false, skipped: true)] }.covered)
    // A full sample does not wait for the other leaves of a dense plant.
    XCTAssertTrue(
      covered {
        $0.leaves = busy
        $0.scanType = .sample
      }.covered)
    XCTAssertEqual(covered().progress, 1)
    XCTAssertEqual(covered { $0.flagged = 1 }.progress, 0.99)
  }

  func testAReachedGoalEndsThePassOnceNothingNewCameForAMoment() {
    XCTAssertEqual(fresh(covered(), 30_000), End(.covered, 1_600))
    // Another leaf every 1.2 s, the last one at 6 s.
    XCTAssertEqual(
      fresh(covered(), 30_000) { min($0, 6_000) / 1_200 + 1 }, End(.covered, 7_600))
    // The spacing of a sample and the walk around the plant are time enough.
    XCTAssertEqual(fresh(covered { $0.scanType = .sample }, 0), End(.covered, 0))
    XCTAssertEqual(fresh(covered { $0.angles = 3 }, 0), End(.covered, 0))
  }

  func testAnArWalkNeedsThreeDirectionsAndNoFullRing() {
    XCTAssertFalse(covered { $0.angles = 2 }.covered)
    XCTAssertTrue(covered { $0.angles = 3 }.covered)
    XCTAssertNil(coverage.update(0, covered { $0.angles = 2 }, progress: 1, blocked: false))
    XCTAssertEqual(
      coverage.update(200, covered { $0.angles = 3 }, progress: 2, blocked: false), .covered)
  }

  func testNothingNewEndsThePassOnlyWithEnoughPhotosAndTime() {
    XCTAssertEqual(fresh(waiting(), 30_000), End(.idle, 6_000))
    // The last new thing came at 5 s.
    XCTAssertEqual(fresh(waiting(), 30_000) { $0 < 5_000 ? 1 : 2 }, End(.idle, 9_000))
    // Two photos are enough only when the plant shows no more than two leaves.
    XCTAssertEqual(fresh(waiting { $0.photos = 2 }, 30_000)?.reason, .time)
    XCTAssertEqual(
      fresh(
        waiting {
          $0.photos = 2
          $0.target = 2
        }, 30_000)?.reason, .idle)
  }

  func testLookingAwayDoesNotLowerTheNumberOfPhotosThePassWaitsFor() {
    func one(_ target: Int) -> LivePassFrame {
      waiting {
        $0.photos = 1
        $0.target = target
      }
    }
    let away = waiting {
      $0.photos = 1
      $0.leaves = []
      $0.target = 0
      $0.finishedLeaves = 0
    }
    XCTAssertNil(run(&coverage, one(3), 1_000))
    XCTAssertEqual(run(&coverage, away, 60_000, from: 1_200)?.reason, .time)
    // A goal that falls while leaves are in view is a real one: the pass gave up on the others.
    var other = LiveCoverage()
    XCTAssertNil(run(&other, one(3), 1_000))
    XCTAssertNil(run(&other, one(1), 1_200, from: 1_200))
    XCTAssertEqual(run(&other, away, 60_000, from: 1_400), End(.idle, 6_000))
  }

  func testTheLongestTimeCountsFromTheFirstPhotoAndNothingEndsWithoutOne() {
    XCTAssertNil(run(&coverage, waiting { $0.photos = 0 }, 60_000))
    XCTAssertNil(
      coverage.update(60_200, covered { $0.photos = 0 }, progress: 1, blocked: false))
    XCTAssertEqual(
      run(&coverage, waiting(), 100_000, from: 60_400) { $0 / 1_000 }, End(.time, 85_400))
  }

  func testATappedLeafWithoutItsPhotoHoldsEveryEndButTheLongestTime() {
    XCTAssertNil(coverage.update(0, covered(), progress: 1, blocked: true))
    XCTAssertEqual(
      run(&coverage, covered(), 60_000, from: 200, blocked: true), End(.time, 25_000))
  }

  func testAPauseIsNotScanning() {
    XCTAssertNil(run(&coverage, waiting(), 3_000))
    XCTAssertNil(coverage.update(63_000, waiting(), progress: 1, blocked: false))
    XCTAssertEqual(run(&coverage, waiting(), 90_000, from: 63_200), End(.idle, 65_000))
  }
}
