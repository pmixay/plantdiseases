import Foundation
import XCTest

@testable import PlantCore

final class LiveModelTests: XCTestCase {
  func testLetterboxAndUprightTile() throws {
    let frame = try LiveGeometry(width: 1920, height: 1080, region: nil)
    XCTAssertEqual(frame.scaledHeight, 360)
    XCTAssertEqual(frame.top, 140)
    let row = LiveRow(cx: 320, cy: 320, w: 320, h: 180, score: 0.4)
    XCTAssertEqual(frame.restore(row), LiveBox(left: 0.25, top: 0.25, right: 0.75, bottom: 0.75, score: 0.4))
    XCTAssertNil(frame.restore(LiveRow(cx: 10, cy: 30, w: 20, h: 10, score: 1)))
    let tile = LiveRegion(x: 500, y: 0, width: 500, height: 500)
    let region = try LiveGeometry(width: 1000, height: 1000, region: tile)
    XCTAssertEqual(region.restore(LiveRow(cx: 320, cy: 320, w: 800, h: 640, score: 1)),
                   LiveBox(left: 0.5, top: 0, right: 1, bottom: 0.5, score: 1))
    XCTAssertThrowsError(try LiveGeometry(width: 800, height: 800, region: tile))
  }

  func testHeadToONNXRowsAndProbe() {
    // At P4 cell (3,2) centre (56,40), distances (16,32,48,64)
    // give corners (40,8) and (104,104).
    let row = LiveRow.decode(cell: 83, stride: 16, l: 1, t: 2, r: 3, b: 4, score: 0.35)
    XCTAssertEqual([row.cx, row.cy, row.w, row.h, row.score], [72, 56, 64, 96, 0.35])
    var values: [Float] = [72, 56, 64, 96, 0.35]
    XCTAssertTrue(values.withUnsafeBufferPointer { row.agrees($0, at: 0, threshold: 0.35) })
    values[4] = 0.349
    XCTAssertFalse(values.withUnsafeBufferPointer { row.agrees($0, at: 0, threshold: 0.35) })
    values[4] = 0.35
    values[1] += 3
    XCTAssertFalse(values.withUnsafeBufferPointer { row.agrees($0, at: 0, threshold: 0.35) })
  }

  func testNMSAndInclusiveThreshold() throws {
    let geometry = try LiveGeometry(width: 640, height: 640, region: nil)
    let decoder = LiveDecoder(LiveThresholds(score: 0.35, iou: 0.5, limit: 2))
    func add(_ x: Float, _ score: Float) throws {
      try decoder.accept(LiveRow(cx: x, cy: 50, w: 20, h: 20, score: score), geometry: geometry)
    }
    try add(25, 0.35)
    try add(50, 0.34)
    try add(75, 0.8)
    try add(76, 0.9)
    XCTAssertEqual(decoder.finish().map(\.score), [0.9, 0.35])
    try add(100, 0.7)
    XCTAssertEqual(decoder.finish().map(\.score), [0.9, 0.7])
    decoder.reset()
    XCTAssertThrowsError(try add(.nan, 1))
    XCTAssertEqual(decoder.finish(), [])
  }

  func testFilterTableMatchesPillowAndPadding() throws {
    let width = PilResize.recordWidth
    var table = [Int32](repeating: 0, count: 7 * width)
    try PilResize.filters(input: 29, output: 5, offset: 1, side: 7, into: &table)
    XCTAssertEqual(table[1], 0)
    XCTAssertEqual(table[6 * width + 1], 0)
    let rgb = (0..<87).map { UInt8(($0 * 13) % 256) }
    let resized = PilResize.resize(rgb, channels: 3, width: 29, height: 1, outWidth: 5, outHeight: 1)
    for i in 0..<5 {
      let p = (i + 1) * width
      var total = 1 << 21
      for j in 0..<Int(table[p + 1]) {
        total += Int(rgb[(Int(table[p]) + j) * 3]) * Int(table[p + 2 + j])
      }
      XCTAssertEqual(total >> 22, Int(resized[i * 3]))
    }
  }

  func testPackOrderAndBindings() throws {
    let hash = String(repeating: "a", count: 64)
    let graphs = ["640": hash, "320": hash]
    let inference: [String: Any] = ["layout": "NHWC", "output_semantics": "boxes_cxcywh_score_pixels",
                                    "normalize_mean": [0, 0, 0], "normalize_std": [1, 1, 1]]
    let classes: [String: Any] = ["model_family": "live_detector", "model_version": "v",
      "graph_sha256": graphs, "inference": inference, "training": ["img_size": 640],
      "detector": ["score_threshold": 0.6, "max_detections": 7]]
    let slot: [String: Any] = ["sha256": hash, "size_bytes": 1, "classes": classes,
                               "classes_sha256": hash, "bundle_sha256": hash]
    let manifest: [String: Any] = ["available": true, "version": "v", "bundle_schema_version": 1,
                                   "models": ["640": slot, "320": slot]]
    let release = try XCTUnwrap(LiveRelease.parse(JSONSerialization.data(withJSONObject: manifest)))
    XCTAssertEqual(release.thresholds, LiveThresholds(score: 0.6, iou: 0.5, limit: 7))
    let off = Data(#"{"available":false}"#.utf8)
    XCTAssertNil(try LiveRelease.parse(off))
    XCTAssertNil(try LivePack.parse(off, release: release))
    var members: [[String: Any]] = LivePack.paths.map {
      ["path": $0, "sha256": hash, "size_bytes": $0 == "detector.f32" ? 168000 : 1]
    }
    func parse() throws -> LivePack? {
      let probe: [String: Any] = ["pattern": "xy-v1", "pixel_atol": 2, "rtol": 0.01,
                                  "score_atol": 0.01, "logit_atol": 0.05]
      let payload: [String: Any] = ["schema": 1, "version": "v", "available": true, "probe": probe,
        "bundle_id": hash, "sources": ["live_detector_640": hash, "live_detector_320": hash,
          "aqua_classes": hash, "detector": hash, "live_onnx": hash, "aqua_onnx": hash,
          "aqua_classifier": hash, "live_classes": hash],
        "sha256": hash, "members": members, "size_bytes": 168009]
      return try LivePack.parse(JSONSerialization.data(withJSONObject: payload), release: release)
    }
    XCTAssertEqual(try parse()?.members.last?.range.upperBound, 168009)
    members[1]["path"] = "../aqua.json"
    XCTAssertThrowsError(try parse())
    members[1]["path"] = "aqua.json"
    members[1]["size_bytes"] = Int.max
    XCTAssertThrowsError(try parse())
    let invalid = #"{"rootModelIdentifier":"m","itemInfoEntries":{"m":{"path":"../model.mlmodel"}}}"#
    XCTAssertThrowsError(try LivePack.checkPackage(Data(invalid.utf8)))
  }
}
