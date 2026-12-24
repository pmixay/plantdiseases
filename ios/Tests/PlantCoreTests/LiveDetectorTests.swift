import Foundation
import XCTest

@testable import PlantCore

extension LiveDetectorProfile {
  /// A sidecar as the live release ships it.
  static func sample(_ size: Int = 320, mean: Double = 0, std: Double = 1) throws
    -> LiveDetectorProfile
  {
    let sha = String(repeating: "a", count: 64)
    let other = String(repeating: "b", count: 64)
    let text = """
      {"class_names": ["leaf"], "model_family": "live_detector", "model_version": "v",
       "graph_sha256": {"\(size)": "\(sha)", "\(960 - size)": "\(other)"},
       "training": {"img_size": \(size)},
       "inference": {"layout": "NHWC", "output_semantics": "boxes_cxcywh_score_pixels",
         "normalize_mean": [\(mean), \(mean), \(mean)], "normalize_std": [\(std), \(std), \(std)]}}
      """
    let classes = try AquaJSON.parse(Data(text.utf8))
    return try LiveDetectorProfile(classes: classes, size: size, version: "v", modelSha: sha)
  }
}

/// Android's `LeafTilesTest`, `DetectorMathTest`, `DetectorInputTest` and the cadence cases of
/// `SpeedTest`.
final class LiveDetectorTests: XCTestCase {
  private var grid = LeafTiles(900, 450)
  private let square = Box(left: 0, top: 0, right: 1, bottom: 1)

  private func leaf(
    _ left: Float, _ top: Float, _ right: Float, _ bottom: Float, _ score: Float
  ) -> LeafDetection {
    LeafDetection(box: Box(left: left, top: top, right: right, bottom: bottom), score: score)
  }

  func testFastFramesRunOnlyTheWholeFrameAndLeaveTheCpuCursorAlone() {
    var cadence = TileCadence()
    var visits = [LeafTile]()
    func visit(_ tile: LeafTile) -> [LeafDetection] {
      visits.append(tile)
      return []
    }
    for index in 0..<6 {
      _ = grid.merge(true, 0.5, tiled: cadence.next(index * 100, cpu: false), detect: visit)
    }
    XCTAssertEqual(visits.filter { $0 == grid.frame }.count, 6)
    XCTAssertEqual(visits.filter { $0 != grid.frame }, grid.corners + grid.corners)
    var cpu = TileCadence()
    visits.removeAll()
    for index in 0..<8 {
      _ = grid.merge(false, 0.5, tiled: cpu.next(index * 150, cpu: true), detect: visit)
    }
    XCTAssertEqual(visits.filter { $0 != grid.frame }, grid.corners)
    var slow = TileCadence()
    XCTAssertEqual(
      [0, 400, 650, 800].map { slow.next($0, cpu: false) }, [true, false, false, true])
  }

  func testAHotPhoneLooksAtCornersHalfAsOften() {
    var cool = TileCadence()
    var hot = TileCadence()
    XCTAssertEqual((0..<11).filter { cool.next($0 * 66, cpu: false, headroom: 0.3) }.count, 3)
    XCTAssertEqual((0..<11).filter { hot.next($0 * 66, cpu: false, headroom: 1) }.count, 2)
  }

  func testTwentyPercentOverlapAndCornerProjectionSurviveOddSizes() {
    XCTAssertEqual(grid.corners.last, LeafTile(x: 400, y: 200, width: 500, height: 250))
    let odd = LeafTiles(901, 451)
    let mapped = odd.corners[3].project(square, odd.frame)
    XCTAssertEqual(mapped.right, 1)
    XCTAssertEqual(mapped.bottom, 1)
    XCTAssertTrue(mapped.left < 0.5 && mapped.top < 0.5)
    let corner = grid.corners[0]
    XCTAssertEqual(corner.cuts(leaf(0, 0, 0.3, 0.3, 1).box, grid.frame), 0)
    let right = corner.cuts(leaf(0.6, 0.2, 1, 0.4, 1).box, grid.frame)
    let bottom = corner.cuts(leaf(0.2, 0.6, 0.4, 1, 1).box, grid.frame)
    XCTAssertTrue(right != 0 && bottom != 0 && right != bottom)
    XCTAssertEqual(corner.cuts(leaf(0.6, 0.6, 1, 1, 1).box, grid.frame), right | bottom)
  }

  func testCpuCyclesCornersAndAcceleratedFramesRunAllFive() {
    for index in 0..<8 { XCTAssertEqual(Array(grid.next(false)), [index % 4]) }
    var visited = [LeafTile]()
    _ = grid.merge(true, 0.5) {
      visited.append($0)
      return []
    }
    XCTAssertEqual(visited, [grid.frame] + grid.corners)
  }

  func testFragmentCannotDisplaceCompleteBoxOrConfirmItself() {
    let partial = leaf(0.7, 0.2, 1, 0.4, 0.95)
    let full = leaf(350 / 900, 50 / 450, 510 / 900, 100 / 450, 0.7)
    let (frame, corner) = (grid.frame, grid.corners[0])
    func merge(_ whole: [LeafDetection]) -> [LeafDetection] {
      grid.merge(true, 0.5) { $0 == frame ? whole : $0 == corner ? [partial, partial] : [] }
    }
    XCTAssertTrue(merge([]).isEmpty)
    XCTAssertEqual(merge([full]), [full])
  }

  func testDifferentTilesCanConfirmAndMergeAtSidecarIou() {
    let corners = grid.corners
    let merged = grid.merge(true, 0.5) {
      switch $0 {
      case corners[0]: return [leaf(0.8, 0.2, 1, 0.4, 0.9)]
      case corners[1]: return [leaf(0, 0.2, 0.2, 0.4, 0.8)]
      default: return []
      }
    }
    XCTAssertEqual(merged.map(\.score), [0.9])
    XCTAssertEqual(merged[0].box.left, 400 / 900, accuracy: 0.0001)
  }

  func testSlicesOfOneLeafCutByTheSameEdgeAreNotASecondLeaf() {
    var tiles = LeafTiles(1080, 1440)
    let whole = leaf(0.45, 0.42, 0.64, 0.58, 0.8)
    // Tiles 0 and 2 both end inside the leaf, at x = 600. Each reports the part it sees.
    func slice(_ tile: LeafTile, _ top: Float, _ bottom: Float) -> LeafDetection {
      let height = Float(tile.height)
      return leaf(
        whole.box.left * 1080 / Float(tile.width), (top * 1440 - Float(tile.y)) / height, 1,
        (bottom * 1440 - Float(tile.y)) / height, 0.9)
    }
    let (frame, corners) = (tiles.frame, tiles.corners)
    func merge(_ found: [LeafDetection]) -> [LeafDetection] {
      tiles.merge(true, 0.5) {
        switch $0 {
        case frame: return found
        case corners[0]: return [slice($0, 0.42, 0.55)]
        case corners[2]: return [slice($0, 0.45, 0.58)]
        default: return []
        }
      }
    }
    XCTAssertEqual(merge([whole]), [whole])
    XCTAssertTrue(merge([]).isEmpty)
  }

  func testASliceInsideACompleteBoxIsDroppedEvenWhenTwoDifferentEdgesConfirmIt() {
    let whole = leaf(0.1, 0.1, 0.9, 0.9, 0.7)
    let (frame, corners) = (grid.frame, grid.corners)
    func merge(_ found: [LeafDetection]) -> [LeafDetection] {
      grid.merge(true, 0.5) {
        switch $0 {
        case frame: return found
        case corners[0]: return [leaf(0.8, 0.4, 1, 0.8, 0.9)]
        case corners[1]: return [leaf(0, 0.4, 0.2, 0.8, 0.8)]
        default: return []
        }
      }
    }
    XCTAssertEqual(merge([]).count, 1)
    XCTAssertEqual(merge([whole]), [whole])
    // Four fifths of a slice inside the leaf make it a part of the leaf.
    func from(_ share: Float) -> LeafDetection {
      leaf(0.1, 0.4 * 250 / 450 + share * 0.4 * 250 / 450, 0.9, 0.9, 0.7)
    }
    XCTAssertEqual(merge([from(0.15)]).count, 1)
    XCTAssertEqual(merge([from(0.25)]).count, 2)
  }

  func testMergedCapBoundsDrawingAndDenseTracksKeepIdsWhenRankReverses() {
    let many = (0..<80).map { index -> LeafDetection in
      let (x, y) = (Float(index % 10) / 10, Float(index / 10) / 10)
      return leaf(x, y, x + 0.05, y + 0.05, 0.8)
    }
    let frame = grid.frame
    let merged = grid.merge(false, 0.5) { $0 == frame ? many : [] }
    // Equal scores keep their order, so the same leaves survive the cap on both phones.
    XCTAssertEqual(merged, Array(many.prefix(64)))
    XCTAssertEqual(grid.merge(false, 0.5, tiled: false) { _ in many }.count, 64)
    let tracker = LeafTracker()
    let before = tracker.update(merged, 0)
    let after = tracker.update(merged.reversed(), 100)
    for track in before { XCTAssertEqual(after.first { $0.id == track.id }?.box, track.box) }
  }

  func testLetterboxCentresTheShortSide() {
    let portrait = DetectorMath.letterbox(400, 800, 320)
    XCTAssertEqual(
      portrait,
      DetectorLetterbox(
        inputSize: 320, resizedWidth: 160, resizedHeight: 320, padLeft: 80, padTop: 0))
    XCTAssertEqual(portrait.restore(0.25, 0, 0.75, 1), square)
    let landscape = DetectorMath.letterbox(800, 400, 320)
    XCTAssertEqual(
      landscape,
      DetectorLetterbox(
        inputSize: 320, resizedWidth: 320, resizedHeight: 160, padLeft: 0, padTop: 80))
    XCTAssertEqual(landscape.restore(0, 0.25, 1, 0.75), square)
    XCTAssertEqual(DetectorMath.letterbox(100, 100, 320).restore(-1, -1, 2, 2), square)
    // 40 x 0.8125 is 32.5, and a half goes to the even side as on the server.
    XCTAssertEqual(DetectorMath.letterbox(64, 40, 52).resizedHeight, 32)
    XCTAssertEqual(DetectorMath.letterbox(64, 56, 48).resizedHeight, 42)
  }

  func testDecodeRowsFiltersInvalidScoresAndRestoresPixelBoxes() {
    let transform = DetectorMath.letterbox(800, 400, 320)
    let decoded = DetectorMath.decode(
      [
        160, 160, 160, 160, 0.9,
        160, 160, 160, 160, 0.34,
        160, 160, 0, 160, 0.99,
        .nan, 160, 160, 160, 0.99,
        160, 160, 160, 160, .nan,
        160, 160, 160, 160, 1.01,
      ], transform, 0.35)
    XCTAssertEqual(decoded, [leaf(0.25, 0, 0.75, 1, 0.9)])
  }

  func testOutputContractUsesThePublishedAnchorCountAndRowsLastLayout() {
    XCTAssertTrue(DetectorMath.outputShapeMatches([1, 2100, 5], 320))
    XCTAssertTrue(DetectorMath.outputShapeMatches([1, 8400, 5], 640))
    XCTAssertFalse(DetectorMath.outputShapeMatches([1, 5, 2100], 320))
    XCTAssertFalse(DetectorMath.outputShapeMatches([2100, 5], 320))
    XCTAssertFalse(DetectorMath.outputShapeMatches([1, 2100, 5], 640))
    XCTAssertFalse(DetectorMath.outputShapeMatches([1, 2100, 5], 416))
  }

  func testNmsKeepsHighestScoringOverlappingBoxAndIndependentBox() {
    let first = leaf(0, 0, 0.6, 0.6, 0.8)
    let apart = leaf(0.7, 0.7, 1, 1, 0.6)
    XCTAssertEqual(
      DetectorMath.nms([apart, leaf(0.1, 0.1, 0.7, 0.7, 0.7), first], 0.5, 8), [first, apart])
    let row = (0..<5).map { index -> LeafDetection in
      let left = Float(index) / 10
      return leaf(left, 0, left + 0.05, 0.05, 1 - left)
    }
    XCTAssertEqual(DetectorMath.nms(row, 0.5, 2), Array(row.prefix(2)))
  }

  /// The digests of Android's `DetectorInputTest` and `server/tests/test_live_resize_parity.py`,
  /// so the three graphs see the same numbers.
  func testPortraitAndLandscapeMatchPillowIncludingPaddingAndNormalizedRgb() throws {
    for (width, height, size, digest) in [
      (321, 503, 320, "a74f78011e33c3122a140bdfc48fa4ef3e698f07bd5b20f0b672563c97bfc011"),
      (751, 577, 640, "991a8d9b40bd7e4d5893ad11472ad872b45c6259d708f7094070ed3cde371e46"),
    ] {
      let box = DetectorMath.letterbox(width, height, size)
      let pixels = (0..<width * height).map { index -> UInt32 in
        let (x, y) = (index % width, index / width)
        let r = UInt32((x * 17 + y * 3) % 256)
        let g = UInt32((x * x + y * 5) % 256)
        let b = UInt32((x * y + 7) % 256)
        return 0xFF00_0000 | r << 16 | g << 8 | b
      }
      let resized = UprightImage.of(pixels, width, height) {
        ResizePlan(width, height, box.resizedWidth, box.resizedHeight).resize($0)
      }
      let input = DetectorInput(try .sample(size))
      let bytes = input.write(resized, box)
      XCTAssertEqual(bytes.count, size * size * 12)
      XCTAssertEqual(testSha256(bytes), digest)
    }
  }

  func testTheLargerGraphRunsOnlyWhereItKeepsUp() {
    XCTAssertTrue(DetectorChoice.large([400, 90, 119, 130]))
    XCTAssertFalse(DetectorChoice.large([100, 120, 121, 130]))
    XCTAssertFalse(DetectorChoice.large([50]))
    XCTAssertFalse(DetectorChoice.large([]))
  }

  func testTheDetectorSeesTheFrameAndOneCornerAndRefusesAnotherShape() throws {
    var inputs = [Int]()
    var rows = [Float](repeating: 0, count: 2100 * 5)
    rows.replaceSubrange(0..<5, with: [160, 160, 64, 64, 0.9])
    let detector = LeafDetector(try .sample(), modelVersion: "v") {
      inputs.append($0.count)
      return rows
    }
    try UprightImage.of([UInt32](repeating: 0, count: 90 * 90), 90, 90) { image in
      XCTAssertEqual(try detector.detect(image).map(\.box), [leaf(0.4, 0.4, 0.6, 0.6, 1).box])
      XCTAssertEqual(inputs, [320 * 320 * 12])
      XCTAssertEqual(try detector.detect(image, tiled: true).count, 2)
      XCTAssertEqual(inputs.count, 3)
      XCTAssertEqual(detector.timing.inference.aggregate().count, 3)
      XCTAssertEqual(detector.timing.frame.aggregate().count, 2)
      rows[9] = .nan
      XCTAssertThrowsError(try detector.detect(image))
      rows[9] = 0
      XCTAssertNoThrow(try detector.detect(image))
      rows.removeLast()
      XCTAssertThrowsError(try detector.detect(image))
    }
  }
}
