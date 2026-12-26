import Foundation
import XCTest
@testable import PlantCore

final class LeafSidesTests: XCTestCase {
  private func pose(_ degrees: Float) -> LeafPose {
    LeafPose(angle: degrees, distance: 1, relativeToLeaf: true)
  }
  private func view(_ degrees: Float?, _ rank: Float = 1.5, hash: UInt64 = 0, size: Int = 240) -> LeafSides.View {
    LeafSides.View(rank: rank, pose: degrees.map(pose), hash: hash, size: size)
  }
  private func photo(_ time: Int) -> LeafPhoto {
    LeafPhoto(id: 1, time: time, target: LeafFake.box, jpeg: LeafFake.jpeg(tag: time))
  }

  func testEverySideMustDifferAndTheOthersAreInRankOrder() {
    var sides = LeafSides(3)
    sides.put(view(0), photo(1))
    XCTAssertFalse(sides.turned(pose(14)))
    XCTAssertFalse(sides.wants(view(14)))
    XCTAssertTrue(sides.turned(pose(15)))
    XCTAssertTrue(sides.wants(view(16, 0.2)))
    sides.put(view(16, 0.2), photo(2))
    XCTAssertFalse(sides.wants(view(8, 3)))
    XCTAssertFalse(sides.turned(pose(-10)))
    sides.put(view(-20, 1.6), photo(3))
    XCTAssertEqual(sides.missing, 0)
    XCTAssertFalse(sides.wants(view(60)))
    XCTAssertEqual(sides.others(nil).map(\.time), [3,1,2])
    XCTAssertEqual(sides.others(1).map(\.time), [3,2])
    sides.put(view(90, 2), photo(4))
    XCTAssertEqual(sides.others(nil).map(\.time), [4,3,1])
    sides.clear()
    XCTAssertEqual(sides.missing, 3)
  }

  func testClearImprovementOfOneSideAndTurningALeafByHand() {
    var sides = LeafSides(3)
    sides.put(view(0), photo(1))
    sides.put(view(30), photo(2))
    XCTAssertFalse(sides.wants(view(5, 1.55)))
    XCTAssertTrue(sides.wants(view(5, 1.6)))
    sides.put(view(5, 1.6), photo(3))
    XCTAssertEqual(sides.others(nil).map(\.time), [3,2])
    XCTAssertFalse(sides.wants(view(5, hash: 0x7fffff)))
    XCTAssertTrue(sides.wants(view(5, hash: 0xffffff)))
  }

  func testWithoutComparableDirectionsBothSizeAndAppearanceMustChange() {
    var sides = LeafSides(3)
    sides.put(view(nil), photo(1))
    XCTAssertFalse(sides.turned(nil))
    XCTAssertFalse(sides.turned(pose(90)))
    XCTAssertFalse(sides.wants(view(nil, hash: .max)))
    XCTAssertFalse(sides.wants(view(nil, size: 320)))
    XCTAssertFalse(sides.wants(view(nil, hash: 0x1ff, size: 320)))
    XCTAssertTrue(sides.wants(view(nil, hash: 0x3ff, size: 320)))
    sides.put(view(40, hash: 0x3ff, size: 320), photo(2))
    let around = LeafPose(angle: 90, distance: 1)
    XCTAssertFalse(sides.turned(around))
    XCTAssertFalse(sides.wants(LeafSides.View(rank: 1.5, pose: around, hash: 0x3ff, size: 320)))
    XCTAssertNil(view(40).angle(LeafPose(angle: .nan, distance: 1, relativeToLeaf: true)))
  }

  func testAnImprovementMovesTheBestWithoutLosingTheFirstSide() {
    let leaf = LeafEvidence(1, sides: 2)
    func take(_ time: Int, _ degree: Float, _ size: Int) {
      let look = LeafLook(quality: LeafQuality(side: size, variance: 200, exposure: 0.5),
                          probabilities: ["healthy": 1], abstained: false, pose: pose(degree))
      leaf.observe(look, at: time) { self.photo(time) }
    }
    take(1, 0, 180)
    take(2, 20, 300)
    take(3, 0, 230)
    XCTAssertEqual(leaf.photo?.time, 2)
    XCTAssertEqual(leaf.photo?.others?.map(\.time), [3])
    take(4, 45, 310)
    XCTAssertEqual(leaf.photo?.others?.map(\.time), [3])
    XCTAssertEqual(leaf.views, 3)
    leaf.release()
    XCTAssertNil(leaf.photo)
    XCTAssertEqual(leaf.views, 0)
    XCTAssertEqual(leaf.sides.count, 0)
  }

  private func track(_ id: Int, size: Float = 0.3) -> LeafTrack {
    let box = LiveBox(left: 0.1, top: 0.1, right: 0.1 + size, bottom: 0.1 + size, score: 1)
    return LeafTrack(id: id, box: box, seen: 1)
  }

  func testARDoesNotConfuseACoverageDirectionWithASideAboveTheLeaf() throws {
    let above = LeafPoint(0, 0.5, 0)
    XCTAssertNil(LeafPose.from(.zero, camera: above))
    XCTAssertNil(LeafPose.from(.zero, camera: .zero, relativeToLeaf: true))
    let overhead = try XCTUnwrap(LeafPose.from(.zero, camera: above, relativeToLeaf: true))
    let near = try XCTUnwrap(LeafPose.from(.zero, camera: LeafPoint(0.01, 0.5, 0), relativeToLeaf: true))
    let far = try XCTUnwrap(LeafPose.from(.zero, camera: LeafPoint(0.2, 0.5, 0), relativeToLeaf: true))
    var sides = LeafSides(2)
    sides.put(.init(rank: 1, pose: overhead, hash: nil, size: 240), photo(1))
    XCTAssertFalse(sides.turned(near))
    XCTAssertTrue(sides.turned(far))
    XCTAssertFalse(sides.turned(LeafPose.from(.zero, camera: LeafPoint(0.2, 0.5, 0))))
  }

  func testOrderAndRetryIntervals() {
    func ids(_ options: LeafInspection...) -> [Int] {
      LeafInspection.choose(options, now: 1000).map(\.id)
    }
    var side = LeafInspection(track: track(1), collected: true, attempted: 100, partial: true, turned: true)
    let sick = LeafInspection(track: track(2), collected: true, attempted: 700, partial: true, turned: true, suspicious: true)
    let failed = LeafInspection(track: track(3), attempted: 100)
    let fresh = LeafInspection(track: track(4))
    let tapped = LeafInspection(track: track(5), locked: true, attempted: 990)
    XCTAssertEqual(ids(side, sick, failed, fresh), [4,2])
    XCTAssertEqual(ids(failed, side, sick), [2,1])
    XCTAssertEqual(ids(failed, side), [1,3])
    XCTAssertEqual(ids(side, sick, tapped), [5,2])
    XCTAssertEqual(LeafInspection.choose([side, sick, failed, fresh], now: 1000, still: true).map(\.id), [4,3])
    side.attempted = 801
    XCTAssertEqual(ids(failed, side), [3])
    side.attempted = 800
    XCTAssertEqual(ids(failed, side), [1,3])
    side.turned = false
    let done = LeafInspection(track: track(6), collected: true, attempted: 100)
    XCTAssertEqual(ids(done, side), [6])
    side.attempted = 300
    XCTAssertEqual(ids(done, side), [1])
  }

  func testAdviceChoosesTheTappedSickOrHeldLeafAndWaitsForImmediateLooks() {
    func advice(_ leaves: [LeafSight], held: Int? = nil, away: Bool = false) -> LeafAdvice {
      LeafAdvice.choose(leaves, still: false, move: false, patient: true, zoom: true, held: held, away: away)
    }
    let one = LeafSight(track: track(1, size: 0.5), collected: true, locked: false, partial: true)
    let sick = LeafSight(track: track(2), collected: true, locked: false, partial: true, suspicious: true)
    let far = LeafSight(track: track(3), collected: false, locked: false, problem: .closer)
    let other = LeafSight(track: track(4), collected: true, locked: false, partial: true)
    let now = LeafSight(track: track(5), collected: false, locked: false)
    let done = LeafSight(track: track(6), collected: true, locked: false)
    let tapped = LeafSight(track: track(1), collected: true, locked: true, partial: true)
    XCTAssertEqual(advice([one,sick,far]), LeafAdvice(hint: .moveAside, id: 2))
    XCTAssertEqual(advice([tapped,sick]), LeafAdvice(hint: .moveAside, id: 1))
    XCTAssertEqual(advice([one,other], held: 4).id, 4)
    XCTAssertEqual(advice([one,other]).id, 1)
    XCTAssertEqual(advice([one,now]).hint, .keep)
    XCTAssertEqual(advice([one,far,far]).hint, .closer)
    XCTAssertEqual(advice([done], away: true).hint, .goBack)
    XCTAssertEqual(advice([done,now], away: true).hint, .keep)
    XCTAssertEqual(advice([], away: true).hint, .find)
  }

  func testMarkPopsOnceForEachSide() {
    var mark = LeafMark()
    for i in 1...3 {
      let t = Double(i)
      XCTAssertEqual(mark.scale(i, at: t), 0, accuracy: 0.001)
      XCTAssertGreaterThan(mark.scale(i, at: t + 0.15), 1)
      XCTAssertEqual(mark.scale(i, at: t + 0.3), 1)
      XCTAssertEqual(mark.scale(i, at: t + 0.5), 1)
    }
  }

  /// A portrait phone has gravity along -Y. Stand it up around X then yaw left about vertical Z.
  private func portrait(_ yaw: Double, zoom: Float = 1) -> LeafAttitude {
    let half = yaw * .pi / 360
    let a = Float(cos(half) / sqrt(2.0)), b = Float(sin(half) / sqrt(2.0))
    return LeafAttitude(w: a, x: a, y: b, z: b, gravity: LeafPoint(0,-1,0), zoom: zoom)
  }

  private func leaf(_ degrees: Double, zoom: Float = 1, up: Float = 0) -> LiveBox {
    let x = 0.5 + Float(tan(degrees * .pi / 180) / tan(32.5 * .pi / 180)) * zoom
    return LiveBox(left: x-0.05, top: 0.45-up, right: x+0.05, bottom: 0.55-up, score: 1)
  }

  func testGravitySelectsDeviceToRoomAndTurningInPlaceCancelsImageMotion() throws {
    let ahead = portrait(0).sight(leaf(0), aspect: 0.5)
    XCTAssertEqual(portrait(0).gravityZ, -1, accuracy: 0.001)
    XCTAssertEqual(portrait(0).inverse.gravityZ, 1, accuracy: 0.001)
    for zoom: Float in [1,2] {
      let yaw = zoom == 1 ? 12.0 : 7.0
      let q = portrait(yaw, zoom: zoom)
      for raw in [q, q.inverse] {
        var aim = LeafAim()
        aim.add(raw, at: 100)
        aim.add(portrait(40), at: 160)
        let exposure = try XCTUnwrap(aim.at(110))
        let fixed = exposure.sight(leaf(yaw, zoom: zoom), aspect: 0.5)
        XCTAssertEqual(ahead.turn(to: fixed), 0, accuracy: 0.1)
      }
    }
    for raw in [portrait(20), portrait(20).inverse] {
      var aim = LeafAim()
      aim.add(raw, at: 100)
      let walked = try XCTUnwrap(aim.at(100)).sight(leaf(0), aspect: 0.5)
      XCTAssertEqual(ahead.turn(to: walked), 20, accuracy: 0.1)
      XCTAssertTrue(walked.valid && walked.relativeToLeaf)
      var sides = LeafSides(2)
      sides.put(.init(rank: 1, pose: ahead, hash: nil, size: 240), photo(1))
      XCTAssertTrue(sides.turned(walked))
    }
    XCTAssertEqual(ahead.turn(to: portrait(0).sight(leaf(15), aspect: 0.5)), 15, accuracy: 0.1)
  }

  func testElevationAndWideCrop() {
    let q = portrait(0)
    XCTAssertEqual(q.sight(leaf(0), aspect: 0.5).elevation, 0, accuracy: 0.1)
    XCTAssertEqual(q.sight(leaf(0, up: -0.3), aspect: 0.5).elevation, 20.9, accuracy: 0.1)
    let edge = LiveBox(left: 0.9, top: 0.45, right: 1, bottom: 0.55, score: 1)
    XCTAssertEqual(q.sight(edge, aspect: 0.75).turn(to: q.sight(edge, aspect: 1)), 0, accuracy: 0.1)
  }

  func testOnlyCloseReadingsAreUsedAndHistoryIsBounded() {
    var aim = LeafAim()
    XCTAssertNil(aim.at(100))
    aim.add(portrait(0), at: 100)
    XCTAssertNotNil(aim.at(60))
    XCTAssertNotNil(aim.at(200))
    XCTAssertNil(aim.at(201))
    for t in 101...5000 { aim.add(portrait(0), at: t) }
    XCTAssertNil(aim.at(100))
    XCTAssertNotNil(aim.at(3500))
    XCTAssertNotNil(aim.at(5050))
  }
}
