import XCTest
@testable import PlantCore

final class LeafTrackingTests: XCTestCase {
  private func leaf(_ left: Float, _ score: Float = 0.9, width: Float = 0.25) -> LiveBox {
    LiveBox(left: left, top: 0.2, right: left + width, bottom: 0.5, score: score)
  }

  func testPriorityOneToOneAndWeakRescue() {
    var tracker = LeafTracker()
    XCTAssertTrue(tracker.update([leaf(0.1, 0.2)], at: 0).isEmpty)
    XCTAssertEqual(tracker.update([leaf(0.1)], at: 100).map(\.id), [1])
    let nearby = tracker.update([leaf(0.1, 0.4), leaf(0.15)], at: 200)
    XCTAssertEqual(nearby.map(\.box), [leaf(0.15)])
    XCTAssertEqual(tracker.update([leaf(0.15, 0.2), leaf(0.6, 0.2)], at: 300).map(\.id), [1])
    XCTAssertTrue(tracker.update([leaf(0.15, 0.1)], at: 350).isEmpty)
    XCTAssertEqual(tracker.update([leaf(0.22), leaf(0.18)], at: 400).map(\.id), [1, 2])
  }

  func testCrossingIgnoresInputOrder() {
    var tracker = LeafTracker()
    _ = tracker.update([leaf(0.1), leaf(0.4)], at: 0)
    _ = tracker.update([leaf(0.3), leaf(0.2)], at: 100)
    XCTAssertEqual(tracker.update([leaf(0.2), leaf(0.3)], at: 200).map(\.box), [leaf(0.3), leaf(0.2)])
  }

  func testShortOcclusionExpiryInvalidAndLateInput() {
    var tracker = LeafTracker()
    XCTAssertTrue(tracker.update([leaf(-0.1), leaf(0.9), leaf(.nan), leaf(0.2, .infinity),
                                  leaf(0.5, width: -0.1)], at: 200).isEmpty)
    XCTAssertTrue(tracker.update([leaf(0.1)], at: 100).isEmpty)
    _ = tracker.update([leaf(0.2)], at: 300)
    XCTAssertTrue(tracker.update([], at: 1200, shift: LeafShift()).isEmpty)
    XCTAssertTrue(tracker.held(at: 1200).isEmpty)
    XCTAssertEqual(tracker.update([leaf(0.2)], at: 1299, shift: LeafShift()).map(\.id), [1])
    _ = tracker.update([], at: 2299)
    XCTAssertTrue(tracker.activeIDs.isEmpty)
    XCTAssertEqual(tracker.update([leaf(0.2)], at: 2300).map(\.id), [2])
  }

  func testPanCarriesMissedLeafAcrossSlowFramesAndStops() {
    func scene(_ offset: Float) -> [LiveBox] {
      (0..<4).map { i in
        let n = Float(i)
        let y: Float = 0.1 + n * 0.15 + n * n * 0.024
        return LiveBox(left: 0.1 + offset, top: y, right: 0.18 + offset, bottom: y + 0.1, score: 0.95)
      }
    }
    var tracker = LeafTracker()
    _ = tracker.update(scene(0), at: 100)
    XCTAssertEqual(tracker.update(Array(scene(0.14).dropFirst().reversed()), at: 500).map(\.id), [2,3,4])
    XCTAssertEqual(tracker.update(scene(0.28).reversed(), at: 900).map(\.box), scene(0.28))
    tracker = LeafTracker()
    let pair = [leaf(0.125, width: 0.1), leaf(0.25, width: 0.1)]
    _ = tracker.update(pair, at: 0)
    let moved = pair.map { LeafShift(dx: 0.125).apply($0) }
    _ = tracker.update(moved, at: 100, locked: 1)
    XCTAssertEqual(tracker.update(moved.reversed(), at: 200, locked: 1).map(\.box), moved)
  }

  func testUniqueRecoveryOnlyAmongUnmatchedEndpoints() {
    func small(_ x: Float) -> LiveBox { leaf(x, width: 0.1) }
    var tracker = LeafTracker()
    _ = tracker.update([small(0.1), small(0.25)], at: 0)
    _ = tracker.update([], at: 100)
    XCTAssertEqual(tracker.update([small(0.25), small(0.175)], at: 200).map(\.box),
                   [small(0.175), small(0.25)])
    tracker = LeafTracker()
    _ = tracker.update([small(0.1)], at: 0)
    _ = tracker.update([], at: 100)
    XCTAssertEqual(tracker.update([small(0.18)], at: 200).first?.id, 1)
    tracker = LeafTracker()
    _ = tracker.update([small(0.1)], at: 0)
    _ = tracker.update([], at: 100)
    XCTAssertFalse(tracker.update([small(0.02), small(0.18)], at: 240).contains { $0.id == 1 })
    tracker = LeafTracker()
    _ = tracker.update([small(0.1)], at: 0)
    XCTAssertTrue(tracker.update([leaf(0.18, 0.4, width: 0.1)], at: 240).isEmpty)
    XCTAssertEqual(tracker.update([small(0.1)], at: 1300, locked: 1).first?.id, 1)
    XCTAssertEqual(tracker.update([small(0.1)], at: 3100, locked: 1).first?.id, 2)
  }

  func testAMissedLeafKeepsItsIDWhenAStillCameraFindsItsNeighbour() {
    func at(_ left: Float, _ top: Float) -> LiveBox {
      LiveBox(left: left, top: top, right: left + 0.14, bottom: top + 0.2, score: 0.9)
    }
    let missed = at(0.1, 0.1), neighbour = at(0.21, 0.1)
    let others = [at(0.5, 0.1), at(0.1, 0.6), at(0.6, 0.65)]
    // Measured in the picture, or voted by the three leaves that stay where they are.
    for shift in [LeafShift(), nil] {
      var tracker = LeafTracker()
      XCTAssertEqual(tracker.update([missed] + others, at: 0, shift: shift).first?.id, 1)
      let second = tracker.update([neighbour] + others, at: 100, shift: shift)
      XCTAssertEqual(second.first { $0.box == neighbour }?.id, 5)
      let third = tracker.update([missed, neighbour] + others, at: 200, shift: shift)
      XCTAssertEqual(third.first { $0.box == missed }?.id, 1)
      XCTAssertEqual(third.first { $0.box == neighbour }?.id, 5)
    }
  }

  func testASmallErrorOfTheMeasuredMoveIsForgiven() {
    var tracker = LeafTracker()
    _ = tracker.update([leaf(0.1, width: 0.06)], at: 0)
    XCTAssertEqual(tracker.update([leaf(0.35, width: 0.06)], at: 100, shift: LeafShift(dx: 0.2)).first?.id, 1)
  }

  func testExtendedLockRequiresStrongUniqueOverlapAndReleaseRestoresExpiry() {
    var tracker = LeafTracker()
    _ = tracker.update([leaf(0.3)], at: 0)
    XCTAssertTrue(tracker.update([leaf(0.3, 0.4)], at: 1000, locked: 1).isEmpty)
    XCTAssertFalse(tracker.update([leaf(0.2), leaf(0.4)], at: 1200, locked: 1).contains { $0.id == 1 })
    XCTAssertTrue(tracker.activeIDs.contains(1))
    _ = tracker.update([], at: 1201)
    XCTAssertFalse(tracker.activeIDs.contains(1))
  }

  func testShiftScaleHoldClippingAndUnknownMotion() {
    var tracker = LeafTracker()
    _ = tracker.update([leaf(0.1)], at: 0)
    let shift = LeafShift(dx: 0.4, scale: 1.2)
    let next = LeafShift(dx: -0.1)
    _ = tracker.update([], at: 300, shift: shift)
    _ = tracker.update([], at: 500, shift: next)
    XCTAssertEqual(tracker.held(at: 600).first?.box, next.apply(shift.apply(leaf(0.1))))
    XCTAssertTrue(tracker.held(at: 601).isEmpty)
    XCTAssertEqual(shift.then(next).since(shift).dx, next.dx, accuracy: 0.0001)
    XCTAssertEqual(tracker.update([next.apply(shift.apply(leaf(0.1)))], at: 700, shift: LeafShift()).first?.id, 1)
    _ = tracker.update([], at: 800)
    XCTAssertEqual(tracker.held(at: 950).count, 1)
    XCTAssertTrue(tracker.held(at: 951).isEmpty)
    tracker = LeafTracker()
    _ = tracker.update([leaf(0.1)], at: 0)
    _ = tracker.update([], at: 100, shift: LeafShift(dx: -0.2))
    XCTAssertEqual(tracker.held(at: 100).first?.box.left, 0)
    _ = tracker.update([], at: 200, shift: LeafShift(dx: -0.08))
    XCTAssertTrue(tracker.held(at: 200).isEmpty)
  }

  func testSamePlaceAfterAnUnknownMoveIsAnotherLeaf() {
    var tracker = LeafTracker()
    _ = tracker.update([leaf(0.2)], at: 0)
    XCTAssertEqual(tracker.update([leaf(0.2)], at: 250).first?.id, 1)
    _ = tracker.update([], at: 400)
    XCTAssertEqual(tracker.update([leaf(0.2)], at: 600).first?.id, 2)
    tracker = LeafTracker()
    _ = tracker.update([leaf(0.2)], at: 0)
    _ = tracker.update([], at: 400, locked: 1)
    XCTAssertEqual(tracker.update([leaf(0.2)], at: 600, locked: 1).first?.id, 1)
  }

  func testStableDepthRequiresFreshStrongProjection() {
    var tracker = LeafTracker()
    let p = LeafPoint(0, 0, 1)
    _ = tracker.update([leaf(0.1)], at: 0, locate: { _ in p })
    _ = tracker.update([leaf(0.1)], at: 100, locate: { _ in p })
    XCTAssertTrue(tracker.update([leaf(0.6, 0.4)], at: 1500, locate: { _ in p }, projects: { _,_ in true }).isEmpty)
    let found = tracker.update([leaf(0.6)], at: 1600, locate: { _ in p }, projects: { _,_ in true })
    XCTAssertEqual(found.first?.id, 1)
    XCTAssertEqual(tracker.update([leaf(0.6)], at: 2900, locate: { _ in p }).first?.id, 2)
    _ = tracker.update([], at: 6600)
    XCTAssertTrue(tracker.activeIDs.isEmpty)
  }

  func testDepthDropoutAndBackgroundPointOnStationaryBox() {
    var tracker = LeafTracker()
    let a = LeafPoint(0, 0, -0.5), b = LeafPoint(0, 0, -1.5)
    _ = tracker.update([leaf(0.1)], at: 0, locate: { _ in a })
    _ = tracker.update([leaf(0.1)], at: 100, locate: { _ in a })
    XCTAssertEqual(tracker.update([leaf(0.1)], at: 200).first?.world, a)
    let reappeared = tracker.update([leaf(0.5)], at: 1400, locate: { _ in a }, projects: { _, _ in true })
    XCTAssertEqual(reappeared.first?.id, 1)
    XCTAssertEqual(tracker.update([leaf(0.5)], at: 1500, locate: { _ in b }).first?.id, 1)
    XCTAssertEqual(tracker.update([leaf(0.4)], at: 1600, locate: { _ in a }).first?.id, 2)
  }

  func testCentreIgnoresBriefDropoutAndUsesMedianDepth() {
    var c = LeafCentring()
    XCTAssertFalse(c.due(5000, ready: true, centred: false))
    XCTAssertFalse(c.due(5700, ready: true, centred: false))
    XCTAssertFalse(c.due(5900, ready: false, centred: false))
    XCTAssertTrue(c.due(6000, ready: true, centred: false))
    XCTAssertFalse(c.due(6033, ready: true, centred: false))
    XCTAssertTrue(c.due(6300, ready: true, centred: false))
    let spots = [LeafSpot(x: 0.4, y: 0.5, measured: 0.5, guess: 0.4),
                 LeafSpot(x: 0.5, y: 0.5, measured: 0.55, guess: 0.4),
                 LeafSpot(x: 0.7, y: 0.5, measured: 2.8, guess: 0.4),
                 LeafSpot(x: 0.45, y: 0.5, measured: nil, guess: 0.4)]
    XCTAssertEqual(c.choose(spots, at: 6300), LeafPoint(0.5, 0.5, 0.55))
    XCTAssertFalse(c.due(6800, ready: true, centred: true))
    XCTAssertFalse(c.due(7300, ready: false, centred: false))
    XCTAssertFalse(c.due(7900, ready: true, centred: false))
    XCTAssertFalse(c.due(8899, ready: true, centred: false))
  }

  func testCentreGuessCanBeRefinedAndManualResetDoesNotWait() {
    var c = LeafCentring()
    let unknown = [LeafSpot(x: 0.4, y: 0.5, measured: nil, guess: 0.4),
                   LeafSpot(x: 0.6, y: 0.5, measured: nil, guess: 0.4)]
    _ = c.due(5000, ready: true, centred: false)
    XCTAssertNil(c.choose(unknown, at: 6100))
    XCTAssertEqual(c.choose(unknown, at: 7600)?.z, 0.4)
    XCTAssertTrue(c.due(7800, ready: true, centred: true))
    XCTAssertNil(c.choose(unknown, at: 8000))
    let measured = [LeafSpot(x: 0.4, y: 0.5, measured: 0.8, guess: 0.4),
                    LeafSpot(x: 0.6, y: 0.5, measured: 0.9, guess: 0.4)]
    XCTAssertEqual(c.choose(measured, at: 8300)?.z, 0.9)
    XCTAssertFalse(c.due(9000, ready: true, centred: true))
    c = LeafCentring()
    XCTAssertEqual(c.choose(unknown, at: 0, asked: true)?.z, 0.4)
    XCTAssertNil(c.choose([], at: 0, asked: true))
  }

  func testDepthRejectsOutliersAndRequiresAMajority() {
    func depth(_ input: [Float]) -> Float? {
      var values = input
      return values.withUnsafeMutableBufferPointer { LeafDepth.consensus($0) }
    }
    XCTAssertNil(depth([0.3, 0.3]))
    XCTAssertNil(depth([0.2, 0.21, 0.22, 1, 1.01, 1.02]))
    XCTAssertEqual(depth([0.41, 0.39, 1, 0.4, 2]), 0.4)
  }

  func testBlockContrastIsIndependentOfResolution() {
    func hash(_ scale: Int, reverse: Bool) -> UInt64? {
      let w = 8 * scale, h = 9 * scale
      var values = [UInt8]()
      for y in 0..<h {
        let v = UInt8(y / scale * 20)
        values += Array(repeating: reverse ? 255 - v : v, count: w)
      }
      return LeafAppearance.hash(values, width: w, height: h)
    }
    XCTAssertEqual(hash(1, reverse: false), UInt64.max)
    XCTAssertEqual(hash(3, reverse: false), UInt64.max)
    XCTAssertEqual(hash(3, reverse: true), 0)
  }

  func testTilingPacingAndInnerEdges() {
    let square = LeafTiles(width: 900, height: 900)
    XCTAssertEqual(square.parts.count, 4)
    XCTAssertEqual(square.parts[3], LiveRegion(x: 400, y: 400, width: 500, height: 500))
    let tall = LeafTiles(width: 1080, height: 1920)
    XCTAssertEqual(tall.parts.count, 2)
    var rule = LeafTileRule()
    XCTAssertTrue(rule.next(tall, last: [], heat: 0, slow: false).isEmpty)
    XCTAssertEqual(rule.next(tall, last: [], heat: 0, slow: false), [tall.parts[0]])
    for _ in 1..<6 { XCTAssertTrue(rule.next(tall, last: [], heat: 2, slow: false).isEmpty) }
    XCTAssertEqual(rule.next(tall, last: [], heat: 2, slow: false), [tall.parts[1]])
    let merged = square.merge([leaf(0.1)], [(square.parts[0], [leaf(0.1), leaf(0.305)])], iou: 0.5)
    XCTAssertEqual(merged, [leaf(0.1)])
    XCTAssertNil(LeafMotion.estimate(Array(repeating: 1, count: 6912), Array(repeating: 1, count: 6912)))
  }

  func testLumaTranslationRotatesIntoPortraitAndZoomChangesScale() throws {
    func grid(_ dx: Double, _ dy: Double, _ scale: Double) -> [UInt8] {
      var grid = [UInt8]()
      for i in 0..<(96 * 72) {
        let x = (Double(i % 96) - 48 - dx) / scale + 48
        let y = (Double(i / 96) - 36 - dy) / scale + 36
        let a = 40 * sin(0.52 * x + 0.07 * y)
        let b = 35 * cos(0.22 * x - 0.42 * y)
        grid.append(UInt8(120 + a + b + 20 * sin(0.4 * y + 0.3 * x)))
      }
      return grid
    }
    let original = grid(0, 0, 1)
    let shift = try XCTUnwrap(LeafMotion.estimate(original, grid(4, -2, 1)))
    XCTAssertEqual(shift.dx, 2 / Float(72), accuracy: 0.002)
    XCTAssertEqual(shift.dy, 4 / Float(96), accuracy: 0.002)
    XCTAssertEqual(shift.scale, 1, accuracy: 0.005)
    let zoom = try XCTUnwrap(LeafMotion.estimate(original, grid(0, 0, 1.05)))
    XCTAssertEqual(zoom.scale, 1.05, accuracy: 0.01)
    XCTAssertEqual(zoom.dx, 0, accuracy: 0.005)
    XCTAssertEqual(zoom.dy, 0, accuracy: 0.005)
  }
}
