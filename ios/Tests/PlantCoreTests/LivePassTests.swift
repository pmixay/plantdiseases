import Foundation
import XCTest

@testable import PlantCore

/// Android's `LivePassTest`. A photo's bytes say which update took it.
final class LivePassTests: XCTestCase {
  private let pass = LivePass()
  private let pests = LivePassTests.sure("pests")
  private let healthy = LivePassTests.sure("healthy")

  private static func sure(_ key: String) -> [String: Float] {
    Dictionary(uniqueKeysWithValues: Diagnosis.labels.map { ($0, $0 == key ? 1 : 0) })
  }

  private var metrics: LiveSessionReport {
    var report = LiveSessionReport.sample(elapsed: 500, frames: 3)
    report.input_size = 320
    report.model_version = "fixture"
    return report
  }

  private func leaf(_ left: Float, _ top: Float, _ right: Float, _ bottom: Float)
    -> LeafDetection
  {
    LeafDetection(box: Box(left: left, top: top, right: right, bottom: bottom), score: 1)
  }

  /// Two halves of the picture. Neither is a whole leaf.
  private var halves: [LeafDetection] { [leaf(0, 0, 0.5, 1), leaf(0.5, 0, 1, 1)] }

  private var dense: [LeafDetection] {
    (0..<12).map {
      let x = 0.05 + Float($0 % 4) * 0.22
      let y = 0.08 + Float($0 / 4) * 0.3
      return leaf(x, y, x + 0.14, y + 0.2)
    }
  }

  private func seen(
    _ probabilities: [String: Float], _ quality: Quality = liveQuality(240), hash: Int64? = 0,
    pose: LeafPose? = nil, abstained: Bool = false
  ) -> LeafObservation {
    LeafObservation(
      quality: quality, probabilities: probabilities, abstained: abstained, appearance: hash,
      pose: pose)
  }
  private var suspected: LeafObservation { seen(pests) }
  private var empty: LeafObservation { LeafObservation(quality: liveQuality(240)) }

  /// An update whose frame encodes as `photo`. Without one, encoding is a mistake or a failure.
  @discardableResult
  private func observe(
    _ detections: [LeafDetection], _ time: Int, photo: UInt8? = nil, in other: LivePass? = nil,
    mayEncode: Bool = true, _ look: (LeafTrack) -> LeafObservation
  ) -> LivePassFrame {
    (other ?? pass).observe(detections, time, inspect: look) {
      XCTAssertTrue(mayEncode, "must stay image-free")
      return photo.map { Data([$0]) }
    }
  }

  func testLockedLeafGetsTheFirstSlotSurvivesOcclusionAndCountsOnceWithoutClearingItsFlag()
    throws
  {
    let initial = observe(dense, 100, photo: 1) { _ in suspected }
    let start = pass.snapshot(metrics)
    XCTAssertEqual(start.total_tracks, 12)
    XCTAssertEqual(start.views_per_track, [10, 2, 0, 0, 0])
    let target = try XCTUnwrap(initial.leaves.last { !$0.checking }?.id)
    pass.lock(target)
    var rest = dense
    rest.remove(at: target - 1)
    let missed = observe(rest, 300, photo: 2) { _ in suspected }
    XCTAssertEqual(missed.lockedId, target)
    XCTAssertFalse(missed.justCaptured)
    XCTAssertFalse(missed.leaves.contains(where: \.locked))
    var order = [Int]()
    let frame = observe(dense.reversed(), 700, photo: 3) {
      order.append($0.id)
      return suspected
    }
    XCTAssertEqual(order.count, 2)
    XCTAssertEqual(order.first, target)
    let locked = frame.leaves.filter(\.locked)
    XCTAssertEqual(locked.map(\.id), [target])
    XCTAssertTrue(
      locked[0].sampled && locked[0].captured && locked[0].primary && locked[0].flagged)
    XCTAssertEqual(frame.finishedLeaves, 1)
    XCTAssertEqual(frame.target, 8)
    XCTAssertTrue(frame.justCaptured)
    XCTAssertNil(frame.endReason)
    let again = observe(dense, 900, photo: 4) { _ in suspected }
    XCTAssertFalse(again.justCaptured)
    XCTAssertEqual(again.finishedLeaves, 1)
    pass.lock(nil)
    let released = observe(dense, 1_000, photo: 5) { _ in suspected }
    XCTAssertNil(released.lockedId)
    XCTAssertFalse(released.leaves.contains(where: \.locked))
    let end = pass.finish(metrics, .user)
    XCTAssertEqual(end.frames.first?.leaf, target)
    XCTAssertEqual(end.frames.first?.jpeg, Data([3]))
    XCTAssertEqual(end.report.total_tracks, 12)
    XCTAssertEqual(end.report.views_per_track, [9, 3, 0, 0, 0])
  }

  func testCaptureRequiresACompleteApprovedLeafAndAnEncodedFrame() {
    var edge = dense[0]
    edge.box.left = 0
    observe([edge], 1) { _ in empty }
    pass.lock(1)
    let clipped = observe([edge], 100, mayEncode: false) { _ in suspected }
    XCTAssertFalse(clipped.justCaptured)
    XCTAssertEqual(clipped.hint, .fitLeaf)
    let unusable = [
      empty, seen(pests, abstained: true), seen(pests, liveQuality(240, blur: 1)),
      seen(pests, liveQuality(159)),
    ]
    for (index, observation) in unusable.enumerated() {
      let frame = observe([dense[0]], 200 + index * 100, mayEncode: false) { _ in observation }
      XCTAssertFalse(frame.justCaptured)
    }
    XCTAssertFalse(observe([dense[0]], 600) { _ in suspected }.justCaptured)
    XCTAssertTrue(observe([dense[0]], 700, photo: 7) { _ in suspected }.justCaptured)
    let end = pass.finish(metrics, .user)
    XCTAssertEqual(end.report.tracks.map(\.views), [1])
    XCTAssertEqual(end.frames.map(\.jpeg), [Data([7])])
  }

  func testTappingAFinishedLeafOnlyChangesThePhotoAndDoesNotReopenTheVerdict() {
    let one = [dense[0]]
    observe(one, 0, photo: 1) { _ in seen(healthy, pose: livePose(0)) }
    let done = observe(one, 100, photo: 2) { _ in seen(healthy, pose: livePose(20)) }
    XCTAssertTrue(done.covered)
    pass.lock(1)
    let captured = observe(one, 200, photo: 3) { _ in seen(pests, pose: livePose(40)) }
    XCTAssertTrue(captured.justCaptured && captured.covered)
    let end = pass.finish(metrics, .user)
    XCTAssertEqual(end.report.tracks.map(\.state), [.healthy])
    XCTAssertEqual(end.report.views_per_track, [0, 0, 1, 0, 0])
    XCTAssertEqual(end.frames.map(\.jpeg), [Data([3]), Data([2])])
  }

  func testTapsCannotBypassSampleSpacingAndExpiredTracksStayInTheHistogram() {
    observe(dense, 0) { _ in empty }
    func capture(_ id: Int, _ time: Int) -> LivePassFrame {
      pass.lock(id)
      return observe(dense, time, photo: 1) { $0.id == id ? suspected : empty }
    }
    XCTAssertEqual(capture(1, 100).finishedLeaves, 1)
    XCTAssertEqual(capture(2, 200).finishedLeaves, 2)
    XCTAssertEqual(capture(3, 300).finishedLeaves, 2)
    XCTAssertEqual(capture(3, 900).finishedLeaves, 2)
    XCTAssertEqual(capture(3, 1_500).finishedLeaves, 2)
    let eligible = capture(3, 1_700)
    XCTAssertEqual(eligible.finishedLeaves, 3)
    XCTAssertFalse(eligible.justCaptured)
    let expired = observe([], 3_600) { _ in empty }
    XCTAssertNil(expired.lockedId)
    XCTAssertEqual(pass.finish(metrics, .user).report.views_per_track, [9, 3, 0, 0, 0])
  }

  func testTappingAPreviouslyIsolatedLeafKeepsTheBetterFrameAndItsOriginalBox() {
    let first = dense[0]
    observe([first], 0, photo: 1) { _ in seen(healthy) }
    pass.lock(1)
    var moved = first
    moved.box = first.box.shifted(0.01, 0)
    let frame = observe([moved, dense[1]], 100, photo: 2) { _ in seen(healthy) }
    XCTAssertTrue(frame.justCaptured)
    XCTAssertNil(frame.endReason)
    let selected = pass.finish(metrics, .user).frames[0]
    XCTAssertEqual(selected.leaf, 1)
    XCTAssertEqual(selected.box, first.box)
    XCTAssertEqual(selected.jpeg, Data([1]))
  }

  func testAFailedCaptureKeepsTheOldPhotoAndACompleteRetryCanReplaceAClippedOne() {
    let whole = dense[0]
    var edge = whole
    edge.box.left = 0
    func attempt(_ scan: LivePass) -> LivePassFrame {
      observe([edge], 0, photo: 1, in: scan) { _ in seen(pests, liveQuality(320)) }
      scan.lock(1)
      return observe([whole], 100, in: scan) { _ in suspected }
    }
    XCTAssertFalse(attempt(pass).justCaptured)
    let previous = pass.finish(metrics, .user).frames
    XCTAssertEqual(previous.map(\.box), [edge.box])
    XCTAssertEqual(previous.map(\.jpeg), [Data([1])])
    let retry = LivePass()
    _ = attempt(retry)
    XCTAssertTrue(observe([whole], 200, photo: 3, in: retry) { _ in suspected }.justCaptured)
    let selected = retry.finish(metrics, .user).frames
    XCTAssertEqual(selected.map(\.box), [whole.box])
    XCTAssertEqual(selected.map(\.jpeg), [Data([3])])
  }

  func testSampleCreditRetryCannotDowngradeTheSelectedPhoto() {
    observe(dense, 0) { _ in empty }
    func tap(_ id: Int, _ time: Int, _ view: LeafObservation, photo: UInt8) -> LivePassFrame {
      pass.lock(id)
      return observe(dense, time, photo: photo) { $0.id == id ? view : empty }
    }
    _ = tap(1, 100, suspected, photo: 1)
    _ = tap(2, 200, suspected, photo: 2)
    XCTAssertEqual(tap(3, 300, suspected, photo: 3).finishedLeaves, 2)
    for time in [900, 1_500] { _ = tap(3, time, empty, photo: 9) }
    XCTAssertEqual(tap(3, 1_700, empty, photo: 9).finishedLeaves, 2)
    let worse = seen(pests, liveQuality(180))
    XCTAssertEqual(tap(3, 1_800, worse, photo: 9).finishedLeaves, 3)
    let photo = pass.finish(metrics, .user).frames.first { $0.leaf == 3 }
    XCTAssertEqual(photo?.jpeg, Data([3]))
  }

  func testSwitchingToSampleModeRequiresFreshEvidenceEvenForPreviouslyFinishedLeaves() {
    let few = Array(dense.prefix(3))
    observe(few, 0, photo: 1) { _ in seen(healthy, pose: livePose(0)) }
    pass.lock(1)
    let second = observe(few, 100, photo: 2) { _ in seen(healthy, pose: livePose(20)) }
    XCTAssertTrue(second.justCaptured)
    XCTAssertNil(second.endReason)
    pass.lock(nil)
    let spike = observe(dense, 200, mayEncode: false) { _ in empty }
    XCTAssertEqual(spike.scanType, .leafByLeaf)
    var frame = observe(dense, 300, mayEncode: false) { _ in empty }
    XCTAssertEqual(frame.scanType, .sample)
    XCTAssertEqual(frame.finishedLeaves, 0)
    var time = 300
    while frame.endReason == nil && time < 30_000 {
      time += 100
      frame = observe(dense, time, photo: 3) { _ in
        seen(healthy, pose: livePose(Float(time) / 5))
      }
    }
    XCTAssertEqual(frame.endReason, .covered)
    XCTAssertEqual(frame.finishedLeaves, 8)
    // Eight leaves at two per 1.5 s need three waits.
    XCTAssertTrue((4_900...6_000).contains(time), "\(time)")
    let report = pass.finish(metrics, .covered).report
    XCTAssertEqual(report.sample_target, 8)
    XCTAssertEqual(report.end_reason, "covered")
  }

  @MainActor
  func testFrameEncodesOnceAndOnlyTheOverlappingLeafIsConfirmed() {
    var encoded = 0
    let frame = pass.observe(halves, 1, inspect: { _ in suspected }) {
      encoded += 1
      return Data([1])
    }
    XCTAssertEqual(encoded, 1)
    XCTAssertNil(frame.endReason)
    XCTAssertEqual(frame.hint, .showUnderside)
    XCTAssertTrue(frame.leaves.allSatisfy { $0.state == .unsure })
    let end = pass.finish(metrics, .user)
    let review = LiveReview(frames: end.frames, overview: end.overview)
    XCTAssertEqual(review.begin().map(\.leaf), [1, 2])
    // The answer is about the left half of the photo.
    var answer = liveAnswer("pests")
    let region = Diagnosis.Detection.Region(x: 0, y: 0, width: 400, height: 600)
    answer.detection = Diagnosis.Detection(
      is_diseased: true, image_width: 800, image_height: 600, regions: [region],
      primary_region: region)
    XCTAssertTrue(review.merge(LiveConfirmation(available: true, results: [answer, answer])))
    let report = review.outcome.map(end.report.reviewed)
    XCTAssertEqual(report?.tracks.map(\.confirmed_class), ["pests", nil])
    XCTAssertEqual(report?.tracks.map(\.state), [.unsure, .unsure])
    XCTAssertEqual(report?.tracks.map(\.probabilities), [pests, pests])
    XCTAssertEqual(report?.total_tracks, 2)
    XCTAssertEqual(report?.completed, true)
  }

  func testEveryLeafOfOneFrameIsSentAsItsOwnPhoto() {
    let target = Box(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9)
    let scan = LivePass { box in
      LeafPhoto(jpeg: Data([box.left < 0.5 ? 1 : 2]), box: target)
    }
    observe(halves, 1, photo: 9, in: scan) { _ in suspected }
    let end = scan.finish(metrics, .user)
    XCTAssertEqual(end.frames.map(\.jpeg), [Data([1]), Data([2])])
    XCTAssertEqual(end.frames.map(\.box), [target, target])
    XCTAssertEqual(end.overview, Data([9]))
  }

  func testMissingModelAbstentionAndBadQualityNeverEncodeOrVote() {
    let unusable = [
      empty, seen(pests, abstained: true), seen(pests, liveQuality(100)),
      seen(pests, liveQuality(240, blur: 3)), seen(pests, liveQuality(240, light: 1)),
    ]
    for (index, observation) in unusable.enumerated() {
      let frame = observe(halves, index, mayEncode: false) { _ in observation }
      XCTAssertTrue(frame.leaves.allSatisfy { $0.state == .scanning })
    }
    let end = pass.finish(metrics, .user)
    XCTAssertTrue(end.frames.isEmpty)
    XCTAssertNil(end.overview)
    XCTAssertEqual(end.report.tracks.map(\.views), [0, 0])
  }

  func testFlagsKeepBothSlotsAndOccludedLeavesAreAbsentButAuditable() {
    let row = (0...5).map { leaf(Float($0) / 6, 0, Float($0 + 1) / 6, 1) }
    var ids = [Int]()
    for time in 0..<3 {
      observe(row, time, photo: 1) {
        ids.append($0.id)
        return suspected
      }
    }
    XCTAssertEqual(ids.count, 6)
    XCTAssertEqual(Set(ids).count, 2)
    XCTAssertTrue(observe([], 1200) { _ in empty }.leaves.isEmpty)
    let end = pass.finish(metrics, .user)
    XCTAssertEqual(end.report.tracks.map(\.id), [1, 2, 3, 4, 5, 6])
    XCTAssertEqual(end.frames.count, 2)
  }

  @MainActor
  func testHealthyAuditPreservesTheLocalDecisionAcrossDisagreement() {
    let one = [leaf(0.02, 0.02, 0.48, 0.98)]
    observe(one, 100, photo: 23) { _ in seen(healthy, liveQuality(320)) }
    let frame = observe(one, 200, photo: 24) { _ in seen(healthy, hash: -1) }
    XCTAssertTrue(frame.covered)
    let end = pass.finish(metrics, .covered)
    // The photo from the other side only fills a free place.
    XCTAssertEqual(end.frames.map(\.jpeg), [Data([23]), Data([24])])
    XCTAssertEqual(end.frames.map(\.view), [0, 1])
    let review = LiveReview(frames: end.frames)
    _ = review.begin()
    var answer = liveAnswer("pests")
    let region = Diagnosis.Detection.Region(x: 0, y: 0, width: 400, height: 600)
    answer.detection = Diagnosis.Detection(
      is_diseased: true, image_width: 800, image_height: 600, regions: [region],
      primary_region: region)
    XCTAssertTrue(review.merge(LiveConfirmation(available: true, results: [answer, answer])))
    let track = review.outcome.map(end.report.reviewed)?.tracks.first
    XCTAssertEqual(track?.audit, true)
    XCTAssertEqual(track?.state, .healthy)
    XCTAssertEqual(track?.probabilities, healthy)
    XCTAssertEqual(track?.confirmed_class, "pests")
  }

  func testSingleLeafFrameIsPreferredEvenWithSlightlyLowerQuality() {
    observe(halves, 1, photo: 1) { _ in suspected }
    observe([halves[0]], 2, photo: 2) { _ in seen(pests, liveQuality(200)) }
    let end = pass.finish(metrics, .user)
    XCTAssertEqual(end.frames.first { $0.leaf == 1 }?.jpeg, Data([2]))
    XCTAssertEqual(end.frames.first { $0.leaf == 2 }?.jpeg, Data([1]))
    XCTAssertEqual(end.report.tracks[0].views, 1)
  }

  func testTheOverviewIsTheFrameWithTheMostWholeLeaves() {
    observe(halves, 1, photo: 1) { _ in suspected }
    observe([leaf(0.1, 0.1, 0.35, 0.4), leaf(0.55, 0.55, 0.85, 0.9)], 2_000, photo: 2) { _ in
      suspected
    }
    observe(halves, 4_000, photo: 3) { _ in suspected }
    XCTAssertEqual(pass.finish(metrics, .user).overview, Data([2]))
  }

  func testTheReportSaysWhyThePassEndedAndWhetherItReachedItsGoal() {
    let frame = observe(halves, 1, photo: 1) { _ in suspected }
    XCTAssertNil(frame.endReason)
    XCTAssertEqual(frame.photos, 2)
    XCTAssertEqual(frame.finishedLeaves, 0)
    XCTAssertEqual(frame.flagged, 2)
    let user = pass.finish(metrics, .user).report
    XCTAssertEqual(user.end_reason, "user")
    XCTAssertFalse(user.covered)
    XCTAssertNil(user.sample_target)
    let covered = LivePass().finish(metrics, .covered).report
    XCTAssertEqual(covered.end_reason, "covered")
    XCTAssertTrue(covered.covered)
  }

  func testThreeAcceptedLooksSettleALeafButOnlyAnotherViewTurnsItGreen() {
    let frames = stride(from: 0, through: 800, by: 200).map { time in
      observe(Array(dense.prefix(2)), time, photo: 1) { $0.id == 1 ? seen(healthy) : empty }
    }
    XCTAssertEqual(frames.map { $0.leaves[0].settled }, [false, false, false, false, true])
    XCTAssertEqual(frames[4].leaves[0].state, .seen)
    XCTAssertEqual(frames[4].finishedLeaves, 1)
  }

  func testTheFirstLeavesInViewDoNotEndThePassBeforeTheNextOneArrives() {
    var frame = observe([dense[0]], 0, photo: 1) { _ in seen(healthy) }
    var time = 0
    // A new leaf comes into view every second.
    while frame.endReason == nil && time < 30_000 {
      time += 100
      let visible = min(6, 1 + time / 1_000)
      frame = observe(Array(dense.prefix(visible)), time, photo: 1) { _ in seen(healthy) }
    }
    XCTAssertEqual(frame.endReason, .covered)
    XCTAssertEqual(frame.finishedLeaves, 6)
    XCTAssertEqual(pass.finish(metrics, .covered).frames.filter { $0.view == 0 }.count, 6)
  }

  func testWhenNoLeafInViewCanBeJudgedTheHintKeepsSayingWhy() {
    let causes: [(LeafObservation, Hint)] = [
      (seen(pests, liveQuality(120)), .closer),
      (seen(pests, liveQuality(240, blur: 10)), .holdStill),
      // The crop is good, so what Aqua refuses is no leaf.
      (seen(pests, abstained: true), .findLeaves),
    ]
    for (observation, hint) in causes {
      let scan = LivePass()
      let frames = stride(from: 0, through: 6_000, by: 100).map { time in
        observe(Array(dense.prefix(2)), time, in: scan, mayEncode: false) { _ in observation }
      }
      let skipped = frames.filter { $0.leaves.allSatisfy(\.skipped) }
      XCTAssertGreaterThan(skipped.count, 20)
      XCTAssertEqual(Set(skipped.map(\.hint)), [hint])
    }
  }

  func testASkippedLeafDoesNotSpeakForTheOthers() {
    // Leaf 1 is always too small. Leaf 2 never gets a photo, so it stays open.
    let frames = stride(from: 0, through: 6_000, by: 100).map { time in
      observe(Array(dense.prefix(2)), time) {
        $0.id == 1 ? seen(pests, liveQuality(120)) : seen(healthy)
      }
    }
    let late = frames.filter { $0.leaves[0].skipped }
    XCTAssertGreaterThan(late.count, 20)
    XCTAssertEqual(Set(late.map(\.hint)), [.keepGoing])
  }

  func testAnAcceptedLookBringsASkippedLeafBack() {
    let one = [dense[0]]
    var frame = observe(one, 0) { _ in seen(healthy, liveQuality(120)) }
    for time in stride(from: 100, through: 3_000, by: 100) {
      frame = observe(one, time) { _ in seen(healthy, liveQuality(120)) }
    }
    XCTAssertTrue(frame.leaves[0].skipped)
    XCTAssertEqual(frame.target, 0)
    XCTAssertEqual(pass.snapshot(metrics).skipped, 1)
    // A refused leaf gets another look after a while.
    for time in stride(from: 3_100, through: 3_700, by: 100) {
      frame = observe(one, time, photo: 1) { _ in seen(healthy) }
    }
    XCTAssertFalse(frame.leaves[0].skipped)
    XCTAssertEqual(frame.target, 1)
    XCTAssertEqual(frame.photos, 1)
    XCTAssertEqual(pass.finish(metrics, .user).report.skipped, 0)
  }

  func testAMissedLeafCountsForASecond() {
    let two = Array(dense.prefix(2))
    func look(_ leaves: [LeafDetection], _ time: Int) -> LivePassFrame {
      observe(leaves, time, photo: 1) { _ in seen(healthy, pose: livePose(Float(time) / 5)) }
    }
    _ = look(two, 0)
    XCTAssertEqual(look(two, 100).finishedLeaves, 2)
    XCTAssertEqual(look([two[0]], 1_099).finishedLeaves, 2)
    XCTAssertEqual(look([two[0]], 1_100).finishedLeaves, 1)
  }

  func testTheHintAsksForTheLeavesThatWereSeenBefore() {
    observe(Array(dense.prefix(3)), 0, photo: 1) { _ in seen(healthy, pose: livePose(0)) }
    let one = observe([dense[0]], 100, photo: 1) { _ in seen(healthy, pose: livePose(20)) }
    XCTAssertTrue(one.leaves[0].settled)
    XCTAssertEqual(one.target, 3)
    XCTAssertEqual(one.hint, .showMore)
  }

  func testATapServesTheLeafWithThePhotoItAlreadyHas() {
    var doubt = healthy
    doubt["healthy"] = 0.5
    doubt["pests"] = 0.5
    observe(Array(dense.prefix(2)), 0, photo: 1) { $0.id == 1 ? suspected : seen(doubt) }
    pass.lock(2)
    XCTAssertEqual(pass.finish(metrics, .user).frames.map(\.leaf), [2, 1])
    // Nor does the pass wait for a better photo of it.
    let other = LivePass()
    for time in [0, 100] {
      observe([dense[0]], time, photo: 1, in: other) { _ in
        seen(healthy, pose: livePose(Float(time) / 5))
      }
    }
    other.lock(1)
    let ends = stride(from: 200, through: 2_000, by: 100).map { time in
      observe([dense[0]], time, in: other) { _ in seen(healthy, liveQuality(blur: 1)) }.endReason
    }
    XCTAssertEqual(ends.compactMap { $0 }.first, .covered)
  }

  func testTheTrackTemperatureReachesEveryLeafOfThePass() {
    var votes = healthy
    votes["healthy"] = 0.98
    votes["pests"] = 0.01
    votes["leaf_spot"] = 0.01
    func state(_ scan: LivePass) -> LeafState? {
      observe([dense[0]], 0, photo: 1, in: scan) { _ in seen(votes, pose: livePose(0)) }
      return observe([dense[0]], 100, photo: 1, in: scan) { _ in
        seen(votes, pose: livePose(20))
      }.leaves.first?.state
    }
    XCTAssertEqual(state(LivePass()), .healthy)
    let softer = LivePass(temperature: 2)
    XCTAssertEqual(state(softer), .seen)
    XCTAssertEqual(softer.snapshot(metrics).track_temperature, 2)
    XCTAssertEqual(softer.finish(metrics, .user).report.track_temperature, 2)
    XCTAssertEqual(pass.finish(metrics, .user).report.track_temperature, 1)
  }

  func testAPhotoThatFailsTheUploadGuardIsNeverKept() {
    let scan = LivePass { _ in
      LeafPhoto(
        jpeg: Data([1]), box: Box(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9), width: 1025,
        height: 700)
    }
    for time in stride(from: 0, through: 3_000, by: 200) {
      let frame = observe(halves, time, photo: 9, in: scan) { _ in suspected }
      XCTAssertEqual(frame.photos, 0)
      XCTAssertEqual(frame.finishedLeaves, 0)
      XCTAssertNil(frame.endReason)
    }
    let end = scan.finish(metrics, .user)
    XCTAssertTrue(end.frames.isEmpty)
    XCTAssertNil(end.overview)
  }

  func testAPauseKeepsThePhotosAndDoesNotEndThePass() {
    let three = Array(dense.prefix(3))
    XCTAssertEqual(observe(three, 0, photo: 1) { _ in seen(healthy) }.photos, 2)
    let after = observe(three, 60_000, photo: 2) { _ in seen(healthy) }
    XCTAssertNil(after.endReason)
    XCTAssertEqual(after.photos, 4)
    XCTAssertEqual(after.leaves.map(\.id), [4, 5, 6])
  }

  func testAnAutomaticZoomStepKeepsTheLeavesAndTheirVotes() {
    // Far enough from the centre that the step moves it out of reach of an ordinary match.
    var one = leaf(0.12, 0.12, 0.2, 0.2)
    observe([one], 0, photo: 1) { _ in seen(healthy, liveQuality(200)) }
    pass.rescale(1.25)
    one.box = one.box.enlarged(1.25)
    let frame = observe([one], 100, photo: 2) { _ in seen(healthy, liveQuality(250), hash: -1) }
    XCTAssertEqual(frame.leaves.map(\.id), [1])
    XCTAssertEqual(frame.leaves.map(\.state), [.seen])
    let end = pass.finish(metrics, .user)
    XCTAssertEqual(end.report.views_per_track, [0, 1, 0, 0, 0])
    XCTAssertEqual(end.frames.map(\.jpeg), [Data([2])])
  }

  func testACheckedLeafKeepsItsMarkInSpaceWhenTheDetectorMissesIt() throws {
    let depth = ArDepthSnapshot.flat()
    let one = [leaf(0.2, 0.4, 0.4, 0.6)]
    func watch(_ boxes: [LeafDetection], _ time: Int, _ depth: ArDepthSnapshot?) -> LivePassFrame {
      pass.observe(
        boxes, time, depth: depth, sector: 0,
        inspect: { _ in
          var pose = livePose(Float(time) / 5)
          pose.leafRelative = true
          return seen(healthy, pose: pose)
        }, encode: { Data([1]) })
    }
    XCTAssertTrue(watch(one, 0, depth).marks.isEmpty)
    XCTAssertEqual(watch(one, 100, depth).marks.map(\.id), [1])
    let missed = watch([], 200, depth)
    XCTAssertTrue(missed.leaves.isEmpty)
    let mark = try XCTUnwrap(missed.marks.first)
    XCTAssertEqual(mark.x, 0.3, accuracy: 0.001)
    XCTAssertEqual(mark.y, 0.5, accuracy: 0.001)
    XCTAssertEqual(missed.angles, 1)
    XCTAssertTrue(watch([], 300, nil).marks.isEmpty)
    // The same leaf under a new ID keeps one mark.
    _ = watch(one, 6_000, depth)
    let again = watch(one, 6_100, depth)
    XCTAssertEqual(again.leaves.map(\.id), [2])
    XCTAssertEqual(again.marks.map(\.id), [2])
  }
}
