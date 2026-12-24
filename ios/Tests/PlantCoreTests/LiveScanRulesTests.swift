import Foundation
import XCTest

@testable import PlantCore

/// Android's `LiveScanRulesTest` and the pure cases of `LiveOverlayViewTest`.
final class LiveScanRulesTests: XCTestCase {
  private let texts = LiveSources.root.appendingPathComponent("android/app/src/main")

  private func shot(
    _ hint: Hint?, light: Hint? = nil, walk: ArDirection? = nil, angles: Int? = nil
  ) -> LiveShot {
    var frame = hint.map { LivePassFrame(leaves: [], hint: $0, target: 3, finishedLeaves: 0) }
    frame?.angles = angles
    let progress = walk.map {
      ArProgress(direction: $0, covered: [], total: 24, current: 0, target: 1)
    }
    return LiveShot(frame: frame, light: light, walk: progress)
  }

  private func first(_ shot: LiveShot) -> String {
    var line = HintLine()
    return line.next(0, shot)
  }

  func testAnAdviceStaysLongEnoughToBeReadUnlessTheNewOneIsAboutLight() {
    var line = HintLine()
    let hold = LiveTuning.HINT_MS
    XCTAssertEqual(line.next(0, shot(.closer)), "live_scan_closer")
    XCTAssertEqual(line.next(hold - 1, shot(.holdStill)), "live_scan_closer")
    XCTAssertEqual(line.next(hold, shot(.holdStill)), "live_scan_still")
    XCTAssertEqual(line.next(hold + 1, shot(.closer, light: .moreLight)), "live_scan_dark")
  }

  func testTheWalkSpeaksOnlyWhenTheLeavesNeedNothing() {
    XCTAssertEqual(first(shot(.keepGoing, walk: .left, angles: 1)), "live_scan_left")
    XCTAssertEqual(first(shot(.moveAround, walk: .higher, angles: 1)), "live_scan_higher")
    XCTAssertEqual(first(shot(.closer, walk: .left, angles: 1)), "live_scan_closer")
    XCTAssertEqual(first(shot(.keepGoing, walk: .left, angles: 3)), "live_scan_continue")
    XCTAssertEqual(first(shot(.keepGoing, walk: .covered, angles: 1)), "live_scan_continue")
  }

  func testBeforeThePlantHasItsPlaceTheWalkSaysWhatToDo() {
    XCTAssertEqual(first(shot(nil, walk: .find)), "live_scan_find")
    XCTAssertEqual(first(shot(nil)), "live_scan_ready")
  }

  /// The names are read from Android's own table, so an advice cannot say something else here.
  func testEveryAdviceHasAndroidsTextInBothLanguages() throws {
    let rules = try String(
      contentsOf: texts.appendingPathComponent(
        "java/com/plantdiseases/app/ui/live/LiveScanRules.kt"), encoding: .utf8)
    func table(_ type: String) throws -> [String: String] {
      let rows = try LiveSources.matches(
        #"\b\#(type)\.(\w+) -> (?:R\.string\.(\w+)|null)"#, in: rules)
      return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1]) })
    }
    let hints = Hint.allCases.map { ($0.rawValue, $0.text) }
    XCTAssertEqual(Dictionary(uniqueKeysWithValues: hints), try table("Hint"))
    let walk: [ArDirection] = [.find, .tracking, .range, .left, .right, .higher, .lower, .covered]
    let directions = walk.map { ("\($0)".uppercased(), $0.text ?? "") }
    XCTAssertEqual(Dictionary(uniqueKeysWithValues: directions), try table("ArDirection"))
    for folder in ["values", "values-ru"] {
      let strings = try String(
        contentsOf: texts.appendingPathComponent("res/\(folder)/strings.xml"), encoding: .utf8)
      for name in hints.map(\.1) + walk.compactMap(\.text) + ["live_scan_ready"] {
        XCTAssertTrue(strings.contains("<string name=\"\(name)\">"), "\(folder) \(name)")
      }
    }
  }

  func testTheTorchIsOfferedAfterASecondOfDarknessAndStays() {
    var torch = TorchOffer()
    XCTAssertFalse(torch.update(0, dark: true))
    XCTAssertFalse(torch.update(900, dark: false))
    XCTAssertFalse(torch.update(1_000, dark: true))
    XCTAssertFalse(torch.update(1_999, dark: true))
    XCTAssertTrue(torch.update(2_000, dark: true))
    // Its own light must not take the button away.
    XCTAssertTrue(torch.update(9_000, dark: false))
  }

  func testAPassOutlivesAPauseOfUpToAMinute() {
    var pause = PauseLimit()
    XCTAssertTrue(pause.resumed(0))
    pause.paused(1_000)
    XCTAssertTrue(pause.resumed(60_999))
    XCTAssertTrue(pause.resumed(900_000))
    pause.paused(1_000)
    XCTAssertFalse(pause.resumed(61_000))
  }

  func testArGivesUpOnlyWhenAPlantInViewGetsNoPlace() {
    func seconds(posed: Bool = false, tracking: Bool = true, anchored: Bool = false, leaves: Bool)
      -> Int?
    {
      var patience = ArPatience()
      return (0...600).first {
        patience.lost(
          $0 * 100, posed: posed, tracking: tracking, anchored: anchored, leaves: leaves)
      }.map { $0 / 10 }
    }
    XCTAssertEqual(seconds(leaves: true), 12)
    XCTAssertEqual(seconds(tracking: false, leaves: false), 12)
    XCTAssertEqual(seconds(anchored: true, leaves: false), 12)
    XCTAssertNil(seconds(leaves: false))
    XCTAssertNil(seconds(posed: true, anchored: true, leaves: true))
    // A long gap counts as one second, and a place in between starts again.
    var patience = ArPatience()
    func lost(_ now: Int, posed: Bool = false) -> Bool {
      patience.lost(now, posed: posed, tracking: true, anchored: false, leaves: true)
    }
    XCTAssertFalse(lost(0))
    XCTAssertFalse(lost(60_000))
    for second in 61...70 { XCTAssertFalse(lost(second * 1_000)) }
    XCTAssertFalse(lost(71_000, posed: true))
    XCTAssertFalse(lost(72_000))
  }

  func testTheFirstRunSheetComesOnceAndThePhotoNoteThreeTimes() throws {
    let suite = "LiveScanRulesTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let intro = LiveIntro(defaults)
    XCTAssertFalse(intro.seen)
    intro.seen = true
    XCTAssertTrue(LiveIntro(defaults).seen)
    for _ in 0..<3 {
      XCTAssertTrue(intro.showsPrivacy)
      intro.scanned()
    }
    XCTAssertFalse(LiveIntro(defaults).showsPrivacy)
  }

  private func leaf(
    _ id: Int, _ side: Float = 0.1, state: LeafState = .seen, settled: Bool = false,
    locked: Bool = false, skipped: Bool = false
  ) -> VisibleLeaf {
    VisibleLeaf(
      id: id, box: Box(left: 0, top: 0, right: side, bottom: side), state: state,
      settled: settled, locked: locked, skipped: skipped)
  }

  private func outlined(_ leaves: [VisibleLeaf], drawn: Set<Int> = []) -> [Int] {
    LeafOutlines.choose(leaves, drawn: drawn).map(\.id)
  }

  func testAtMostEightLeavesHaveAnOutlineAndTheTappedAndDoubtfulOnesComeFirst() {
    let sizes = (1...10).map { leaf($0, Float($0) / 20) }
    XCTAssertEqual(
      outlined(sizes + [leaf(11, 0.01, state: .unsure), leaf(12, 0.01, locked: true)]),
      [12, 11, 10, 9, 8, 7, 6, 5])
    XCTAssertEqual(outlined((1...9).map { leaf($0) }), Array(1...8))
  }

  func testAnOutlineIsNotHandedOverWhenAnotherLeafIsALittleLarger() {
    let leaves = [leaf(1, 0.1)] + (2...9).map { leaf($0, 0.11) }
    XCTAssertTrue(outlined(leaves, drawn: [1]).contains(1))
    XCTAssertFalse(outlined(leaves).contains(1))
  }

  func testALeafTheScanDoesNotWaitForHasNoOutline() {
    XCTAssertEqual(outlined([leaf(1, skipped: true), leaf(2)], drawn: [1]), [2])
    XCTAssertEqual(outlined([leaf(1, locked: true, skipped: true)]), [1])
  }

  func testTheColourDoesNotTellHowHealthyALeafIs() {
    for state in [LeafState.scanning, .seen, .unsure, .healthy, .diseased] {
      XCTAssertEqual(LeafTone(leaf(1, state: state, settled: true)), .looking)
      let doubt = state == .unsure || state == .diseased
      XCTAssertEqual(LeafTone(leaf(1, state: state)), doubt ? .closer : .looking)
    }
    XCTAssertEqual(LeafTone(leaf(1, state: .unsure, locked: true)), .chosen)
  }

  func testATapChoosesTheSmallestLeafThereAndTheSecondTapLetsItGo() {
    let leaves = [leaf(1, 0.5), leaf(2, 0.2, skipped: true)]
    func tap(_ at: Float, _ chosen: Int? = nil) -> Int? {
      LeafOutlines.tapped(at, at, leaves, chosen: chosen)
    }
    XCTAssertEqual(tap(0.1), 2)
    XCTAssertNil(tap(0.1, 2))
    XCTAssertEqual(tap(0.4), 1)
    XCTAssertEqual(tap(0.4, 2), 1)
    // The chosen leaf is let go even where a smaller one lies over it.
    XCTAssertNil(tap(0.1, 1))
    XCTAssertNil(tap(0.7, 1))
  }

  func testAnOutlineGlidesToItsNewPlaceUnlessMotionIsReduced() throws {
    let near = leaf(1, 0.25)
    let far = VisibleLeaf(id: 1, box: near.box.shifted(0.5, 0), state: .seen)
    var ease = OutlineEase()
    ease.move(0, [near], animate: true)
    // A leaf that just appeared is where it is.
    XCTAssertFalse(ease.moving(0))
    XCTAssertEqual(ease.at(0, 1), near.box)
    ease.move(1_000, [far], animate: true)
    XCTAssertTrue(ease.moving(1_000))
    XCTAssertEqual(ease.at(1_000, 1), near.box)
    XCTAssertEqual(try XCTUnwrap(ease.at(1_060, 1)).left, 0.375)
    XCTAssertEqual(ease.at(1_120, 1), far.box)
    XCTAssertFalse(ease.moving(1_120))
    XCTAssertNil(ease.at(1_120, 2))
    ease.move(2_000, [near], animate: false)
    XCTAssertEqual(ease.at(2_000, 1), near.box)
    XCTAssertFalse(ease.moving(2_000))
  }

  func testTheLightOfThePictureIsMeasuredOnAGrid() {
    // 40 x 20 with rows of 48: white only where the grid of 16 looks.
    var pixels = [UInt32](repeating: 0xFF00_0000, count: 48 * 20)
    for (x, y) in [(0, 0), (16, 0), (32, 0)] { pixels[y * 48 + x] = 0xFFFF_FFFF }
    let light = pixels.withUnsafeBufferPointer {
      UprightImage($0.baseAddress!, width: 40, height: 20, stride: 48).exposure()
    }
    XCTAssertEqual(light, 0.5, accuracy: 0.005)
    XCTAssertEqual(
      Guidance.lightingHint(UprightImage.of([0xFF00_0000], 1, 1) { $0.exposure() }), .moreLight)
  }
}
