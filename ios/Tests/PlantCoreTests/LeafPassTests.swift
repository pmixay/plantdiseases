import XCTest
@testable import PlantCore

final class LeafPassTests: XCTestCase {
  private let dense: [LiveBox] = (0..<12).map { i in
    let x: Float = 0.05 + Float(i % 4) * 0.22
    let y: Float = 0.08 + Float(i / 4) * 0.3
    return LiveBox(left: x, top: y, right: x + 0.14, bottom: y + 0.2, score: 1)
  }
  private let target = LiveBox(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9, score: 1)
  private func look(_ side: Int = 240, healthy: Float = 0, variance: Double = 200,
                    light: Float = 0.5, unclear: Bool = false) -> LeafLook {
    LeafLook(quality: LeafQuality(side: side, variance: variance, exposure: light),
             probabilities: ["healthy": healthy, "pests": 1 - healthy], abstained: unclear)
  }
  @discardableResult private func see(_ pass: LeafPass, _ now: Int, _ boxes: [LiveBox],
                                     shift: LeafShift? = LeafShift(), still: Bool = false,
                                     upright: Bool = true, aspect: Float = 1,
                                     direction: Float? = nil, fail: Bool = false,
                                     inspect: ((Int) -> LeafLook)? = nil) -> LeafSnapshot {
    let tracks = pass.begin(boxes, at: now, shift: shift, still: still, upright: upright, aspect: aspect)
    let looks = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, inspect?($0.id) ?? look()) })
    return pass.finish(looks, pose: direction.map { LeafPose(angle: $0, distance: 1) }, centred: true,
                       photo: { id, _ in
      fail ? nil : LeafPhoto(id: id, time: now, target: self.target, jpeg: Data([UInt8(id)]))
    }, wide: { Data([UInt8(boxes.count)]) })
  }

  func testGoalCountsTogetherAgesOutAndKeepsRoom() {
    var p = LeafPlan()
    p.update(now: 0, visible: 40, counted: 40, open: 40, collected: 0)
    p.update(now: 2999, visible: 5, counted: 5, open: 5, collected: 0)
    XCTAssertEqual(p.goal, 8)
    p.update(now: 3000, visible: 5, counted: 5, open: 5, collected: 0)
    XCTAssertEqual(p.goal, 5)
    p.update(now: 9100, visible: 1, counted: 1, open: 1, collected: 5)
    XCTAssertEqual(p.goal, 6)
    p.update(now: 12300, visible: 0, counted: 0, open: 0, collected: 5)
    XCTAssertEqual(p.goal, 5)
    XCTAssertFalse(p.complete)
  }

  func testQuietTimeRestartsAndTappedLeafGetsMoreTime() {
    var p = LeafPlan()
    p.update(now: 0, visible: 3, counted: 3, open: 3, collected: 0)
    p.update(now: 100, visible: 3, counted: 3, open: 0, collected: 3, gained: true)
    p.update(now: 1000, visible: 4, counted: 3, open: 0, collected: 3, rest: true, appeared: true)
    for t in stride(from: 1100, through: 4900, by: 100) {
      p.update(now: t, visible: 3, counted: 3, open: 0, collected: 3)
    }
    XCTAssertFalse(p.complete)
    p.update(now: 5000, visible: 3, counted: 3, open: 0, collected: 3)
    XCTAssertTrue(p.complete)
    for tapped in [false, true] {
      p = LeafPlan()
      let end = tapped ? 25100 : 10100
      for t in stride(from: 100, through: end, by: 100) {
        p.update(now: t, visible: 4, counted: 4, open: 1, collected: 3, gained: t == 100, tapped: tapped)
        XCTAssertEqual(p.complete, t == end)
      }
    }
  }

  func testTwoLeavesAllowFourQuietSecondsButThreeCanSettleEarlier() {
    for count in [2,3] {
      var plan = LeafPlan()
      plan.update(now: 0, visible: count, counted: count, open: count, collected: 0)
      let end = count == 2 ? 5000 : 3000
      for time in stride(from: 1000, through: end, by: 100) {
        plan.update(now: time, visible: count, counted: count, open: 0, collected: count, gained: time == 1000)
        XCTAssertEqual(plan.complete, time == end)
      }
    }
  }

  func testGlimpsedSecondLeafDoesNotHoldThePass() {
    var plan = LeafPlan()
    plan.update(now: 0, visible: 2, counted: 2, open: 2, collected: 0)
    plan.update(now: 1000, visible: 2, counted: 2, open: 0, collected: 1, gained: true)
    for time in stride(from: 1100, through: 5000, by: 100) {
      plan.update(now: time, visible: 1, counted: 1, open: 0, collected: 1)
      XCTAssertEqual(plan.complete, time == 5000)
    }
  }

  func testLeafLostAndFoundIsNotCountedTwice() {
    let p = LeafPass()
    for t in [0, 100] { see(p, t, [dense[0], dense[1]]) }
    XCTAssertEqual(p.selected.count, 2)
    for t in [200, 300] { see(p, t, [dense[0], dense[2]]) { self.look($0 == 3 ? 120 : 240) } }
    for t in stride(from: 400, through: 4200, by: 100) {
      XCTAssertEqual(see(p, t, [dense[0]]).complete, t == 4200)
    }
  }

  func testSwingToTheNextLeafDoesNotInheritTheCheckMark() {
    let p = LeafPass(), one = [dense[0]]
    for t in [0, 100] { see(p, t, one) }
    XCTAssertEqual(p.selected.count, 1)
    see(p, 300, [], shift: nil)
    XCTAssertEqual(see(p, 600, one, shift: nil).leaves.first?.collected, false)
    see(p, 700, one)
    XCTAssertEqual(p.selected.count, 2)
  }

  func testOneGoodLookSmallGoalAndLateFrame() {
    let p = LeafPass(), one = [dense[0]]
    XCTAssertTrue(see(p, 0, one).photos.isEmpty)
    XCTAssertEqual(see(p, 100, one).photos.count, 1)
    for t in stride(from: 200, through: 4000, by: 100) { XCTAssertFalse(see(p, t, one).complete) }
    XCTAssertTrue(see(p, 4100, one).complete)
    XCTAssertEqual(see(p, 4200, dense).photos.count, 1)
    XCTAssertEqual(p.overview, Data([1]))
    XCTAssertEqual(p.collected.first?.rank, .suspicious)
  }

  func testDensePlantSendsEightIncludingHealthy() {
    let p = LeafPass()
    var seen = Set<Int>()
    for t in stride(from: 0, through: 600, by: 100) {
      let state = see(p, t, dense) { id in
        XCTAssertTrue(seen.insert(id).inserted)
        return self.look(healthy: 1)
      }
      XCTAssertEqual(state.photos.count, min(8, t / 50))
      XCTAssertEqual(state.complete, t == 600)
    }
    XCTAssertEqual(seen.count, 12)
    XCTAssertEqual(p.snapshot.goal, 8)
    XCTAssertEqual(Set(p.selected.map(\.jpeg)).count, 8)
    XCTAssertTrue(p.collected.allSatisfy { $0.rank == .seen })
    XCTAssertEqual(p.total, 12)
  }

  private var ordered: [LiveBox] {
    dense.enumerated().map { i, b in
      LiveBox(left: b.left, top: b.top, right: b.right - Float(i) * 0.003, bottom: b.bottom, score: 1)
    }
  }

  func testWorseLeavesTakeTheHealthiestPlacesOnlyWithEnoughGain() {
    for gain: Float in [0.29, 0.3, 1] {
      let p = LeafPass()
      for t in stride(from: 0, through: 600, by: 100) {
        see(p, t, ordered) { id in self.look(healthy: id > 10 ? 1 - gain : 1) }
      }
      XCTAssertTrue(p.snapshot.complete)
      let report = p.report(LeafMetrics())
      XCTAssertEqual(report.judged_leaves, 12)
      XCTAssertEqual(report.swaps, gain < 0.3 ? 0 : 2)
      XCTAssertEqual(report.local.filter { $0.replaced == true && $0.sides == 0 }.count, report.swaps)
      XCTAssertEqual(report.local.filter { $0.sides == 1 }.count, 8)
      if gain >= 0.3 {
        XCTAssertEqual(p.selected.prefix(2).map(\.id), [11, 12])
        XCTAssertEqual(p.snapshot.photos.prefix(2).map(\.id), [11, 12])
      }
    }
  }

  func testTapProtectsAPlaceAndTakesOneWhenFull() throws {
    let p = LeafPass(sides: 3)
    for t in stride(from: 0, through: 400, by: 100) {
      see(p, t, ordered) { self.look(healthy: $0 == 1 ? 1 : 0.8) }
    }
    p.tap(1)
    for t in [500, 600] { see(p, t, ordered) }
    let ids = Set(p.selected.map(\.id))
    XCTAssertEqual(ids.count, 8)
    XCTAssertTrue(ids.isSuperset(of: [1,9,10,11,12]))
    let free = try XCTUnwrap((1...12).first { !ids.contains($0) })
    p.tap(free)
    see(p, 700, ordered) { _ in self.look(healthy: 1) }
    XCTAssertEqual(Set(p.selected.prefix(2).map(\.id)), [1, free])
    XCTAssertEqual(p.selected.count, 8)
    XCTAssertEqual(p.selected.first(where: { $0.id == free })?.time, 700)
  }

  func testFailedReplacementKeepsTheOldPhotoAndVotes() {
    let p = LeafPass(sides: 2)
    for t in stride(from: 0, through: 400, by: 100) { see(p, t, ordered) { _ in self.look(healthy: 1) } }
    see(p, 500, ordered, fail: true)
    XCTAssertEqual(p.selected.map(\.id), Array(1...8))
    XCTAssertEqual(p.report(LeafMetrics()).swaps, 0)
    XCTAssertTrue(p.collected.allSatisfy { $0.views == 1 })
  }

  @discardableResult
  private func side(_ pass: LeafPass, _ boxes: [LiveBox], at time: Int, degrees: Float,
                    sick: Set<Int> = []) -> [Int] {
    let pose = LeafPose(angle: degrees, distance: 1)
    let slots = pass.begin(boxes, at: time, shift: LeafShift(), poseOf: { _ in pose })
    var looks = [Int: LeafLook]()
    for t in slots {
      var sample = look(healthy: sick.contains(t.id) ? 0 : 1)
      sample.pose = pose
      looks[t.id] = sample
    }
    pass.finish(looks, photo: { id, _ in
      LeafPhoto(id: id, time: time, target: self.target, jpeg: LeafFake.jpeg(tag: time / 100 + id * 20))
    }, wide: { nil })
    return slots.map(\.id)
  }

  func testThreeSidesAndAReviewWithNinePhotos() {
    let p = LeafPass(sides: 3), boxes = Array(ordered.prefix(3))
    for t in stride(from: 0, through: 4500, by: 100) { side(p, boxes, at: t, degrees: 0) }
    XCTAssertFalse(p.snapshot.complete)
    XCTAssertEqual(p.snapshot.sides, 3)
    XCTAssertEqual(p.snapshot.advice.hint, .moveAside)
    XCTAssertNotNil(p.snapshot.advice.id)
    XCTAssertTrue(p.snapshot.leaves.allSatisfy { $0.partial && $0.sides == 1 })
    for t in stride(from: 4600, through: 5500, by: 100) { side(p, boxes, at: t, degrees: 10) }
    XCTAssertTrue(p.selected.allSatisfy { $0.count == 1 })
    for t in stride(from: 5600, through: 6200, by: 100) { side(p, boxes, at: t, degrees: 16) }
    XCTAssertTrue(p.selected.allSatisfy { $0.count == 2 })
    for t in stride(from: 6300, through: 7000, by: 100) { side(p, boxes, at: t, degrees: -20) }
    XCTAssertTrue(p.snapshot.complete)
    XCTAssertTrue(p.snapshot.leaves.allSatisfy { !$0.partial && $0.sides == 3 })
    XCTAssertEqual(p.snapshot.steps, 6)
    XCTAssertEqual(p.report(LeafMetrics()).sides_target, 3)
    XCTAssertTrue(p.report(LeafMetrics()).local.allSatisfy { $0.sides == 3 })
    XCTAssertTrue(p.selected.allSatisfy { $0.time <= 200 })
    XCTAssertEqual(Set(LeafParts(p.selected).frames.map(\.jpeg)).count, 9)
  }

  func testSickLeavesGetTheNextSideFirst() {
    let p = LeafPass(sides: 3), boxes = Array(ordered.prefix(6))
    for t in stride(from: 0, through: 1000, by: 100) { side(p, boxes, at: t, degrees: 0, sick: [5,6]) }
    XCTAssertEqual(Set(side(p, boxes, at: 1300, degrees: 20, sick: [5,6])), [5,6])
  }

  func testMissingLeafAndThePatienceForASide() {
    let p = LeafPass(sides: 3), boxes = Array(ordered.prefix(3))
    for t in stride(from: 0, through: 1000, by: 100) { side(p, boxes, at: t, degrees: 0) }
    for t in stride(from: 1100, through: 4500, by: 100) {
      side(p, Array(boxes.dropFirst()), at: t, degrees: t <= 2000 ? 20 : 40)
    }
    XCTAssertFalse(p.snapshot.complete)
    XCTAssertTrue(p.snapshot.leaves.allSatisfy { !$0.partial })
    XCTAssertEqual(p.snapshot.advice.hint, .goBack)
    let stuck = LeafPass(sides: 3)
    for t in stride(from: 0, through: 10200, by: 100) {
      side(stuck, boxes, at: t, degrees: 0)
      XCTAssertEqual(stuck.snapshot.complete, t == 10200)
    }
    XCTAssertEqual(stuck.selected.map(\.count), [1,1,1])
  }

  func testMissingSidesAndUnseenLeavesHoldEvenAFullPass() {
    var p = LeafPlan()
    for t in stride(from: 0, through: 19100, by: 100) {
      p.update(now: t, visible: 12, counted: 12, open: 4, collected: 8,
               gained: t == 0 || t == 9100, partial: t < 9100 ? 8 : 1)
      XCTAssertEqual(p.complete, t == 19100)
    }
    for partial in [0, 1] {
      p = LeafPlan()
      p.update(now: 0, visible: 12, counted: 12, open: 4, collected: 8, gained: true,
               partial: partial, unseen: 1 - partial)
      XCTAssertFalse(p.complete)
      p.update(now: 100, visible: 12, counted: 12, open: 4, collected: 8)
      XCTAssertTrue(p.complete)
    }
  }

  func testThirdsSplitFromTopOrLeftAndGiveWay() {
    let tracks = dense.enumerated().map { LeafTrack(id: $0.offset, box: $0.element, seen: 1) }
    var spread = LeafSpread(tracks, collected: [0,1,2], waiting: [3,4])
    spread.tried(3, collected: true)
    XCTAssertTrue(spread.waits(0))
    XCTAssertFalse(spread.waits(4))
    spread.tried(4, collected: false)
    XCTAssertFalse(spread.waits(0))
    let flat = LeafSpread(Array(tracks.prefix(4)), collected: [], waiting: [])
    XCTAssertEqual(flat.thirds[0], 0)
    XCTAssertEqual(flat.thirds[3], 2)
    XCTAssertEqual(spread.thirds[7], 1)
    XCTAssertEqual(spread.thirds[11], 2)
  }

  func testTappedGoesFirstReservesSlotAndRemainsFirstOnRelease() {
    let p = LeafPass()
    see(p, 0, dense)
    p.tap(6)
    var order = [Int]()
    for t in stride(from: 100, through: 1200, by: 100) {
      see(p, t, dense) { id in
        order.append(id)
        return self.look(id == 6 ? 120 : 240)
      }
    }
    XCTAssertEqual(order.first, 6)
    XCTAssertEqual(p.selected.count, 7)
    XCTAssertFalse(p.snapshot.complete)
    see(p, 1300, dense) { id in self.look(healthy: id == 6 ? 1 : 0) }
    XCTAssertEqual(p.selected.first?.id, 6)
    p.tap(6)
    XCTAssertNil(p.locked)
    XCTAssertEqual(p.selected.first?.id, 6)
    XCTAssertTrue(p.snapshot.complete)
  }

  func testRefusalNeedsTwoGoodLooksAndClearPhotoReplacesUnclear() {
    let p = LeafPass(), one = [dense[0]]
    see(p, 0, one)
    see(p, 100, one) { _ in self.look(unclear: true) }
    XCTAssertTrue(p.selected.isEmpty)
    see(p, 200, one) { _ in self.look(unclear: true) }
    XCTAssertEqual(p.collected.first?.views, 0)
    see(p, 1000, one)
    XCTAssertEqual(p.selected.first?.time, 1000)
    XCTAssertEqual(p.collected.first?.views, 1)
    see(p, 1800, one) { _ in self.look(180) }
    XCTAssertEqual(p.selected.first?.time, 1000)
  }

  func testFailureLeavesNoVoteAndReturningLeafCannotFillTwoSlots() {
    let p = LeafPass(), one = [dense[0]]
    see(p, 0, one)
    see(p, 100, one, fail: true)
    XCTAssertTrue(p.selected.isEmpty)
    see(p, 200, one)
    see(p, 1400, [])
    see(p, 1500, one)
    XCTAssertEqual(p.selected.count, 1)
    XCTAssertTrue(p.snapshot.leaves.first?.collected == true)
    XCTAssertEqual(p.total, 2)
  }

  func testReturnsWithinOneSecondAfterFourAndAfterTwelve() {
    for delay in [500, 4000, 12000] {
      let pass = LeafPass()
      see(pass, 0, [dense[0]], still: true)
      see(pass, 100, [])
      let move = LeafShift(dx: 0.22)
      let slots = pass.begin([move.apply(dense[0])], at: delay, shift: move)
      XCTAssertTrue(slots.isEmpty)
      let state = pass.finish([:], photo: { _, _ in nil }, wide: { nil })
      XCTAssertEqual(pass.total, delay < 1000 ? 1 : 2)
      XCTAssertEqual(state.leaves.first?.collected, delay < 10000)
      if delay > 10000 {
        see(pass, delay + 100, [dense[1]])
        XCTAssertEqual(pass.selected.count, 2)
      } else {
        XCTAssertEqual(pass.selected.map(\.id), [1])
      }
    }
  }

  func testUnknownMotionAppearanceAndSimilarNeighbours() throws {
    let pass = LeafPass()
    var same = look()
    same.hash = 0
    see(pass, 0, [dense[0]], still: true) { _ in same }
    _ = pass.begin([], at: 100)
    _ = pass.finish([:], photo: { _, _ in nil }, wide: { nil })
    let slots = pass.begin([dense[2], dense[3]], at: 4000, still: true)
    XCTAssertEqual(slots.count, 2)
    let first = try XCTUnwrap(slots.first)
    let second = try XCTUnwrap(slots.last)
    XCTAssertFalse(pass.recognize(first, appearance: 127))
    XCTAssertTrue(pass.recognize(first, appearance: 63))
    XCTAssertFalse(pass.recognize(second, appearance: 0))
    let state = pass.finish([second.id: same], photo: { id, _ in
      LeafPhoto(id: id, time: 4000, target: self.target, jpeg: Data([2]))
    }, wide: { nil })
    XCTAssertEqual(state.leaves.filter(\.collected).count, 2)
    XCTAssertEqual(Set(pass.selected.map(\.id)), Set([1, second.id]))
  }

  func testReturnByWorldPlaceOutlivesImageMemory() {
    for distance: Float in [0.039, 0.041] {
      let pass = LeafPass(ar: true)
      let tracks = pass.begin([dense[0]], at: 0, still: true, locate: { _ in LeafPoint(0, 0, 1) })
      var same = look()
      same.hash = 42
      _ = pass.finish(Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, same) }), photo: { id, _ in
        LeafPhoto(id: id, time: 0, target: self.target, jpeg: Data([1]))
      }, wide: { nil })
      let slots = pass.begin([dense[3]], at: 12000, still: true, locate: { _ in LeafPoint(distance, 0, 1) })
      XCTAssertEqual(slots.isEmpty, distance < 0.04)
      if let other = slots.first { XCTAssertFalse(pass.recognize(other, appearance: same.hash)) }
      let state = pass.finish([:], photo: { _, _ in nil }, wide: { nil })
      XCTAssertEqual(state.leaves.first?.collected, distance < 0.04)
    }
  }

  func testClippingLightingAndSharpnessFloors() {
    XCTAssertEqual(look(120, variance: 0, light: 0).quality.problem, .dark)
    XCTAssertEqual(look(120, variance: 0).quality.problem, .closer)
    XCTAssertEqual(look(160, variance: 49).quality.problem, .steady)
    XCTAssertEqual(look(light: 1).quality.problem, .glare)
    for light: Float in [45 / Float(255), 225 / Float(255)] {
      XCTAssertNil(look(160, variance: 50, light: light).quality.problem)
    }
    let p = LeafPass()
    let clipped = LiveBox(left: 0, top: 0.3, right: 0.6, bottom: 0.8, score: 1)
    for t in stride(from: 0, through: 2000, by: 100) { see(p, t, [clipped]) }
    XCTAssertEqual(p.snapshot.advice.hint, .fit)
    XCTAssertTrue(p.selected.isEmpty)
    XCTAssertFalse(p.snapshot.complete)
  }

  func testTwoOfManyCannotFinishAndSmallLeafRetriesSlowly() {
    let p = LeafPass()
    var attempts = [Int]()
    for t in stride(from: 0, through: 30000, by: 100) {
      see(p, t, Array(dense.prefix(5))) { id in
        if id == 4 { attempts.append(t) }
        return self.look(id > 2 ? 120 : 200)
      }
    }
    XCTAssertFalse(p.snapshot.complete)
    XCTAssertEqual(p.selected.count, 2)
    XCTAssertEqual(p.snapshot.advice.hint, .zoom)
    XCTAssertTrue(zip(attempts, attempts.dropFirst()).allSatisfy { $1 - $0 >= 300 })
  }

  func testStillCanCollectEightAndTwoEmptyStillsStopRequests() {
    for succeeds in [true, false] {
      let p = LeafPass()
      for t in stride(from: 0, through: 700, by: 100) {
        see(p, t, dense) { _ in self.look(120) }
      }
      XCTAssertTrue(p.snapshot.wantsStill)
      var count = 0
      see(p, 800, dense, still: true) { _ in
        count += 1
        return self.look(succeeds ? 240 : 100)
      }
      XCTAssertEqual(count, 12)
      if succeeds {
        XCTAssertEqual(p.selected.count, 8)
        XCTAssertTrue(p.snapshot.complete)
      } else {
        see(p, 900, dense, still: true) { _ in self.look(100) }
        for t in stride(from: 1000, through: 1800, by: 100) {
          see(p, t, dense) { _ in self.look(100) }
        }
        XCTAssertFalse(p.snapshot.wantsStill)
      }
    }
  }

  func testARGatesLargePlantByDirectionAndReleasesAtWall() {
    for wall in [false, true] {
      let p = LeafPass(ar: true)
      for t in stride(from: 0, through: 600, by: 100) { see(p, t, dense, direction: 0) }
      XCTAssertEqual(p.selected.count, 4)
      if wall {
        for t in stride(from: 700, through: 6500, by: 100) { see(p, t, dense, direction: 0) }
      } else {
        see(p, 700, dense, direction: 30)
        see(p, 800, dense, direction: 30)
        XCTAssertEqual(p.selected.count, 6)
        see(p, 900, dense, direction: 60)
        see(p, 1000, dense, direction: 60)
        XCTAssertEqual(p.snapshot.directions.covered.count, 3)
      }
      XCTAssertTrue(p.snapshot.complete)
    }
    let p = LeafPass(ar: true)
    for t in stride(from: 0, through: 4100, by: 100) { see(p, t, [dense[0]], direction: 0) }
    XCTAssertTrue(p.snapshot.complete)
  }

  func testDirectionsHeightRangeAndHysteresis() {
    var ring = LeafDirections()
    for (point, expected) in [(LeafPoint(0.01,0,-1),0), (LeafPoint(1,0,0.01),3),
                              (LeafPoint(-0.01,0,1),6), (LeafPoint(-0.01,0,-1),11)] {
      ring.observe(LeafPose.from(.zero, camera: point), visible: true)
      XCTAssertEqual(ring.current, expected)
    }
    for p: LeafPoint in [.zero, .init(0,0,-0.05), .init(0.15,1,0), .init(0,0,-5), .init(.nan,0,-1)] {
      XCTAssertNil(LeafPose.from(.zero, camera: p))
    }
    ring = LeafDirections()
    ring.observe(LeafPose(angle: 20, distance: 1), visible: true)
    XCTAssertEqual(ring.target, 1)
    ring.observe(LeafPose(angle: 10, distance: 1), visible: true)
    XCTAssertEqual(ring.target, 1)
    ring.observe(LeafPose(angle: 345, distance: 1), visible: true)
    XCTAssertEqual(ring.target, 10)
    for i in 0..<12 { ring.observe(LeafPose(angle: Float(i * 30), distance: 1), visible: true) }
    XCTAssertNil(ring.target)
    XCTAssertEqual(ring.covered.count, 12)
  }

  func testHintPriorityHoldAndAlternateAdvice() {
    var hold = LeafAdviceHold()
    let first = LeafAdvice(hint: .closer, id: 2), second = LeafAdvice(hint: .steady, id: 1)
    XCTAssertEqual(hold.next(first, at: 0), first)
    XCTAssertEqual(hold.next(second, at: 1199), first)
    XCTAssertEqual(hold.next(second, at: 1200), second)
    XCTAssertEqual(hold.next(first, at: 1201, urgent: true), first)
    func sight(_ id: Int, _ problem: LeafHint, tap: Bool = false) -> LeafSight {
      LeafSight(track: LeafTrack(id: id, box: dense[id], seen: 0), collected: false, locked: tap, problem: problem)
    }
    let leaves = [sight(1,.steady), sight(2,.closer), sight(3,.closer)]
    XCTAssertEqual(LeafAdvice.choose(leaves, still: false, move: false, patient: true, zoom: true, held: 2), first)
    XCTAssertEqual(LeafAdvice.choose([sight(0,.steady,tap: true)], still: true, move: true,
                                     patient: false, zoom: true, held: nil).hint, .angle)
  }

  func testPhotosCarryTheThirdOfTheirLeaf() {
    let p = LeafPass()
    for t in stride(from: 0, through: 400, by: 100) { see(p, t, [dense[0], dense[4], dense[8]]) }
    XCTAssertEqual(p.selected.sorted { $0.id < $1.id }.map(\.band), [0, 1, 2])
    let flat = LeafPass()
    for t in [0, 100] { see(flat, t, [dense[0], dense[1]]) }
    XCTAssertEqual(flat.selected.map(\.band), [nil, nil])
  }

  /// The camera moves down the plant: the leaf at the top of the picture is not an upper leaf.
  func testBandsFollowTheCameraAndASwingLeavesTheLeafWithoutOne() {
    for shift in [LeafShift(dy: -0.3), nil] {
      let p = LeafPass()
      for t in [0, 100] { see(p, t, [dense[0], dense[4]]) }
      see(p, 200, [], shift: shift)
      for t in [300, 400] { see(p, t, [dense[5]]) }
      let bands = p.selected.sorted { $0.id < $1.id }.map(\.band)
      XCTAssertEqual(bands, shift == nil ? [0, 2, nil] : [0, 1, 2])
    }
  }

  /// Six flat leaves at one height, half a metre from the camera, three of them nearer to the
  /// person. A phone that looks down sees those lower in the picture.
  func testLeavesOnOneLevelSeenFromAboveHaveNoBand() {
    func row(_ degrees: Float) -> [LiveBox] {
      let a: Float = degrees * .pi / 180
      let level: Float = cos(a)
      let slope: Float = sin(a)
      let focus: Float = 0.9
      return (0..<6).map { (i: Int) -> LiveBox in
        let away: Float = i < 3 ? -0.05 : 0.05
        let zoom: Float = focus / (0.5 + away * level)
        let across: Float = Float(i % 3 - 1) * 0.08
        let x: Float = 0.5 + zoom * across * 4 / 3
        let y: Float = 0.5 - zoom * away * slope
        let w: Float = zoom * 0.025 * 4 / 3
        let h: Float = zoom * 0.025 * max(0.3, slope)
        return LiveBox(left: x - w, top: y - h, right: x + w, bottom: y + h, score: 1)
      }
    }
    func bands(_ degrees: Float, upright: Bool) -> Set<Int?> {
      let pass = LeafPass()
      for t in stride(from: 0, through: 1200, by: 100) {
        see(pass, t, row(degrees), upright: upright, aspect: 0.75)
      }
      XCTAssertEqual(pass.selected.count, 6)
      XCTAssertNotNil(pass.overview)
      return Set(pass.selected.map(\.band))
    }
    let tilts: [Float] = [0, 5, 10, 15, 20, 25, 30, 45, 60, 90]
    for degrees in tilts {
      let a: Float = degrees * .pi / 180
      let y: Float = cos(a)
      let z: Float = sin(a)
      let upright: Bool = LeafBand.upright(LeafPoint(0, -y, -z))
      XCTAssertEqual(bands(degrees, upright: upright), [nil], "\(degrees)")
      // From a low angle the length of the leaves alone tells it, from a high one the tilt has to.
      XCTAssertEqual(bands(degrees, upright: true), degrees < 30 ? [nil] : [0, 2], "\(degrees)")
    }
  }

  /// A look down in between: its images place no leaf and still carry the placed ones along.
  func testOnlyUprightImagesPlaceLeavesAndTheOthersCarryThem() {
    let cases: [(last: Bool, bands: [Int?])] = [(true, [0, 1, 2]), (false, [0, 2, nil])]
    for (last, expected) in cases {
      let p = LeafPass()
      for t in [0, 100] { see(p, t, [dense[0], dense[4]]) }
      see(p, 200, [], shift: LeafShift(dy: -0.1), upright: false)
      see(p, 300, [], shift: LeafShift(dy: -0.2), upright: false)
      for t in [400, 500] { see(p, t, [dense[5]], upright: last) }
      XCTAssertEqual(p.selected.sorted { $0.id < $1.id }.map(\.band), expected)
    }
    // One of three has a place, whatever the tilted images and the overview show.
    let p = LeafPass()
    for t in [0, 100] { see(p, t, [dense[0]]) }
    for t in [200, 300, 400] { see(p, t, [dense[0], dense[4], dense[8]], upright: false) }
    XCTAssertEqual(p.overview, Data([3]))
    XCTAssertEqual(p.selected.map(\.band), [nil, nil, nil])
    see(p, 500, [dense[0], dense[4], dense[8]])
    XCTAssertEqual(p.selected.sorted { $0.id < $1.id }.map(\.band), [0, 1, 2])
  }

  func testARBandsAreHeightsInSpace() {
    let p = LeafPass(ar: true)
    let row = [dense[0], dense[1], dense[2]]
    for t in [0, 100, 200] {
      let tracks = p.begin(row, at: t, shift: LeafShift(), upright: false, locate: { LeafPoint(0, -$0.x, 0) })
      _ = p.finish(Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, look()) }), centred: true,
                   photo: { id, _ in LeafPhoto(id: id, time: t, target: self.target, jpeg: Data([1])) }, wide: { nil })
    }
    XCTAssertEqual(p.selected.sorted { $0.id < $1.id }.map(\.band), [0, 1, 2])
  }

  func testLeavesSideBySideHaveNoBandHoweverCloseTheCamera() {
    let p = LeafPass()
    let row = (0..<4).map { i -> LiveBox in
      let left: Float = 0.05 + Float(i) * 0.23
      let top: Float = i == 3 ? 0.3 : 0.36
      return LiveBox(left: left, top: top, right: left + 0.2, bottom: top + 0.3, score: 1)
    }
    for t in [0, 100, 200] { see(p, t, row) }
    XCTAssertEqual(p.selected.map(\.band), [nil, nil, nil, nil])
    see(p, 300, [], shift: LeafShift(scale: 6))
    XCTAssertEqual(p.selected.map(\.band), [nil, nil, nil, nil])
  }

  func testOneDepthReadingOfTheFloorMovesNoLeaf() {
    for step: Float in [0, 0.3] {
      let p = LeafPass(ar: true)
      for t in stride(from: 0, through: 400, by: 100) {
        let tracks = p.begin(Array(dense.prefix(4)), at: t, shift: LeafShift(), locate: { box in
          let i = (box.left - 0.05) / 0.22
          let height: Float = t == 400 && i > 2.5 ? -2 : -i.rounded() * step
          return LeafPoint(i, height, 0)
        })
        _ = p.finish(Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, look()) }), centred: true,
                     photo: { id, _ in LeafPhoto(id: id, time: t, target: self.target, jpeg: Data([1])) }, wide: { nil })
      }
      let expected: [Int?] = step == 0 ? [nil, nil, nil, nil] : [0, 1, 2, 2]
      XCTAssertEqual(p.selected.sorted { $0.id < $1.id }.map(\.band), expected)
    }
  }

  /// The detector misses a collected leaf once, its photo goes over to a neighbour that looks the
  /// same, and the leaf comes back as itself.
  func testALeafThatLostItsPhotoToANeighbourComesBackUnderItsOwnId() throws {
    let p = LeafPass(), a = dense[0], b = dense[2]
    var same = look()
    same.hash = 0
    for (i, boxes) in [[a], [a], [a, b], [b], [a, b], [a, b]].enumerated() {
      let tracks = p.begin(boxes, at: i * 100, shift: LeafShift())
      let slots = tracks.filter { !p.recognize($0, appearance: same.hash) }
      _ = p.finish(Dictionary(uniqueKeysWithValues: slots.map { ($0.id, same) }), photo: { id, _ in
        LeafPhoto(id: id, time: i * 100, target: self.target, jpeg: LeafFake.jpeg(tag: id))
      }, wide: { nil })
      XCTAssertEqual(Set(p.selected.map(\.id)).count, p.collected.count)
    }
    XCTAssertEqual(p.collected.count, 2)
    XCTAssertNoThrow(try LeafSubmission(photos: p.selected, overview: nil, outlines: [], metrics: LeafMetrics()).confirm())
  }

  func testTemperatureSoftensTheFusedVotesAndKeepsTheirOrder() {
    func fused(_ temperature: Double) -> [String: Float] {
      let leaf = LeafEvidence(1, temperature: temperature)
      leaf.observe(look(healthy: 0.9), at: 1) { LeafPhoto(id: 1, time: 1, target: self.target, jpeg: Data([1])) }
      return leaf.fused
    }
    XCTAssertEqual(fused(1)["healthy"] ?? 0, 0.9, accuracy: 0.0001)
    let soft = fused(2)
    XCTAssertEqual(soft["healthy"] ?? 0, 0.75, accuracy: 0.0001)
    XCTAssertEqual(soft.values.reduce(0, +), 1, accuracy: 0.0001)
    XCTAssertGreaterThan(fused(0.5)["healthy"] ?? 0, 0.98)
  }
}
