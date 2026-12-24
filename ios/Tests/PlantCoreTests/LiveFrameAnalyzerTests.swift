import Foundation
import XCTest

@testable import PlantCore

/// Android's `LiveFrameAnalyzerTest`, and the way from pixels to a finished pass.
final class LiveFrameAnalyzerTests: XCTestCase {
  private struct Broken: Error {}

  private let side = 640

  /// A sharp grey pattern, bright enough for the light gate.
  private lazy var sharp: [UInt32] = (0..<side * side).map {
    ($0 % side / 8 + $0 / side / 8) % 2 == 0 ? 0xFF50_5050 : 0xFFB0_B0B0
  }

  /// Four leaves in the corners of a 320 graph.
  private func corners(_ boxes: [(Float, Float)] = [(80, 80), (240, 80), (80, 240), (240, 240)])
    -> [Float]
  {
    var rows = [Float](repeating: 0, count: 2100 * 5)
    for (i, center) in boxes.enumerated() {
      rows.replaceSubrange(i * 5..<i * 5 + 5, with: [center.0, center.1, 100, 100, 0.9])
    }
    return rows
  }

  private func aquaProfile() throws -> AquaProfile {
    let names = Diagnosis.labels.map { "\"\($0)\"" }.joined(separator: ",")
    let text = """
      {"class_names": [\(names)], "model_family": "aqua", "model_version": "v",
       "training": {"img_size": 32, "eval_resize_ratio": 1.05},
       "inference": {"layout": "NHWC", "tta": "none", "output_semantics": "logits",
         "normalize_mean": [0.485, 0.456, 0.406], "normalize_std": [0.229, 0.224, 0.225]},
       "ood": {"max_logit_floor": 2, "max_logit_scope": "plant_only"}}
      """
    return try AquaProfile(classes: try AquaJSON.parse(Data(text.utf8)), version: "v")
  }

  private func logits(_ key: String, _ value: Float = 9) -> [Float] {
    Diagnosis.labels.map { $0 == key ? value : 0 }
  }

  private func analyzer(
    delegate: String = "cpu", aqua: LiveAqua? = nil, rows: [Float]? = nil,
    encoder: @escaping LiveFrameAnalyzer.JpegEncoder = { _, _, _, _ in Data([1]) }
  ) throws -> LiveFrameAnalyzer {
    let rows = rows ?? corners()
    let detector = LeafDetector(try .sample(), modelVersion: "v", delegate: delegate) { _ in rows }
    return LiveFrameAnalyzer(
      detector: detector, aqua: aqua, trackTemperature: 1.5, encoder: encoder)
  }

  private var metrics: LiveSessionReport { .sample(elapsed: 0, frames: 1) }

  private func run(_ analyzer: LiveFrameAnalyzer, _ time: Int = 0) throws -> LivePassFrame {
    try UprightImage.of(sharp, side, side) { try analyzer.analyze($0, time) }
  }

  func testAnAcceleratedDetectorLeavesTimeForOneMoreLook() throws {
    for (delegate, looks) in [
      ("cpu", LiveTuning.INSPECTIONS), ("metal", LiveTuning.INSPECTIONS_FAST),
    ] {
      let analyzer = try analyzer(delegate: delegate)
      let frame = try run(analyzer)
      XCTAssertGreaterThanOrEqual(frame.leaves.count, 4)
      let report = analyzer.snapshot(metrics)
      XCTAssertEqual(frame.leaves.filter(\.checking).count, looks)
      XCTAssertEqual(report.crop_checks, looks)
      XCTAssertEqual(report.delegate, delegate)
    }
  }

  func testAPassGoesFromPixelsToPhotosAndAReport() throws {
    var sizes = [[Int]]()
    let aqua = LiveAqua(profile: try aquaProfile()) { _ in self.logits("pests") }
    let analyzer = try analyzer(aqua: aqua) { pixels, width, height, _ in
      XCTAssertEqual(pixels.count, width * height)
      sizes.append([width, height])
      return Data([UInt8(sizes.count)])
    }
    let frame = try run(analyzer)
    XCTAssertEqual(frame.photos, 2)
    XCTAssertEqual(frame.flagged, 2)
    XCTAssertTrue(frame.leaves.filter(\.checking).allSatisfy { $0.state == .unsure })
    // The whole picture for the plant, and one narrow crop for each leaf.
    XCTAssertEqual(sizes.filter { $0 == [640, 640] }.count, 1)
    XCTAssertEqual(sizes.count, 3)
    XCTAssertTrue(sizes.allSatisfy { $0 == [640, 640] || (240...242).contains($0[0]) })
    let end = analyzer.finish(metrics, .user)
    XCTAssertEqual(end.frames.count, 2)
    XCTAssertNotNil(end.overview)
    let report = end.report
    XCTAssertEqual(report.track_temperature, 1.5)
    XCTAssertEqual(report.input_size, 320)
    XCTAssertEqual(report.model_version, "v")
    XCTAssertEqual(report.detector_accelerator, "cpu")
    XCTAssertEqual(report.aqua_accelerator, "cpu-xnnpack")
    XCTAssertEqual(report.aqua_calls, 2)
    XCTAssertEqual(report.small_crops, 0)
    XCTAssertEqual(report.detector_frames, 1)
    for value in [
      report.detector_ms, report.prepare_ms, report.runner_ms, report.detect_inference_mean_ms,
      report.detect_frame_p90_ms, report.decode_nms_mean_ms, report.tracker_mean_ms,
      report.aqua_crop_mean_ms, report.aqua_inference_p90_ms, report.aqua_frame_mean_ms,
      report.jpeg_mean_ms, report.aqua_ms,
    ] { XCTAssertNotNil(value) }
    XCTAssertNil(report.thermal_start)
  }

  func testAPictureAquaRefusesGivesNoVote() throws {
    for logits in [logits("pests", 1.9), logits("not_a_plant")] {
      let analyzer = try analyzer(aqua: LiveAqua(profile: try aquaProfile()) { _ in logits })
      let frame = try run(analyzer)
      XCTAssertEqual(frame.photos, 0)
      XCTAssertTrue(frame.leaves.allSatisfy { $0.state == .scanning })
      XCTAssertEqual(analyzer.snapshot(metrics).aqua_calls, 2)
    }
  }

  func testAFailingModelEndsTheUpdateWithItsError() throws {
    let profile = try aquaProfile()
    let broken = try analyzer(aqua: LiveAqua(profile: profile) { _ in throw Broken() })
    XCTAssertThrowsError(try run(broken)) { XCTAssertTrue($0 is Broken) }
    for logits in [[Float](), [Float](repeating: .nan, count: Diagnosis.labels.count)] {
      let odd = try analyzer(aqua: LiveAqua(profile: profile) { _ in logits })
      XCTAssertThrowsError(try run(odd))
    }
  }

  func testAnUnusableCropNeverReachesAqua() throws {
    let aqua = LiveAqua(profile: try aquaProfile()) { _ in
      XCTFail("Aqua must not run")
      return []
    }
    let analyzer = try analyzer(aqua: aqua)
    let grey = [UInt32](repeating: 0xFF80_8080, count: side * side)
    let frame = try UprightImage.of(grey, side, side) { try analyzer.analyze($0, 0) }
    XCTAssertEqual(frame.hint, .holdStill)
    XCTAssertEqual(analyzer.snapshot(metrics).aqua_calls, 0)
    let small = Array(sharp.prefix(320 * 320))
    let next = try UprightImage.of(small, 320, 320) { try analyzer.analyze($0, 100) }
    // The advice stays long enough to be read.
    XCTAssertEqual(next.hint, .holdStill)
    let later = try UprightImage.of(small, 320, 320) { try analyzer.analyze($0, 1_000) }
    XCTAssertEqual(later.hint, .closer)
    XCTAssertEqual(analyzer.snapshot(metrics).small_crops, 4)
  }

  func testAPhotoThatIsTooLargeGetsALowerQualityOnce() throws {
    var qualities = [Double]()
    let aqua = LiveAqua(profile: try aquaProfile()) { _ in self.logits("pests") }
    let analyzer = try analyzer(aqua: aqua, rows: corners([(160, 160)])) { _, _, _, quality in
      qualities.append(quality)
      return Data(count: quality > 0.8 ? UploadGuard.maxBytes + 1 : 5)
    }
    XCTAssertEqual(try run(analyzer).photos, 1)
    XCTAssertEqual(qualities, [0.9, 0.75, 0.9, 0.75])
    XCTAssertEqual(analyzer.finish(metrics, .user).frames.map(\.jpeg.count), [5])
  }

  func testTheAnchorSeesOnlyLeavesThatCouldStartATrack() throws {
    var rows = corners([(80, 80), (240, 240)])
    rows[9] = LeafTracker.startScore - 0.01
    let analyzer = try analyzer(rows: rows)
    let boxes = try UprightImage.of(sharp, side, side) { try analyzer.locate($0) }
    XCTAssertEqual(boxes.count, 1)
    XCTAssertEqual(try XCTUnwrap(boxes.first).centerX, 0.25, accuracy: 0.001)
    XCTAssertEqual(analyzer.snapshot(metrics).total_tracks, 0)
  }

  func testARegionOfTheCameraImageGivesAquaTheSameNumbersAsThePhoto() throws {
    let profile = try aquaProfile()
    var random = SplitMix(7)
    let pixels = (0..<90 * 70).map { _ in UInt32(truncatingIfNeeded: random.next()) }
    let area = PixelArea(Box(left: 0.1, top: 0.2, right: 0.9, bottom: 0.8), 90, 70)
    let bytes = (0..<area.height).flatMap { y in
      (0..<area.width).flatMap { x -> [UInt8] in
        let pixel = pixels[(area.top + y) * 90 + area.left + x]
        return [UInt8(pixel >> 16 & 255), UInt8(pixel >> 8 & 255), UInt8(pixel & 255)]
      }
    }
    let region = UprightImage.of(pixels, 90, 70) { profile.input($0, area) }
    XCTAssertEqual(region.count, 32 * 32 * 3)
    XCTAssertEqual(
      region, profile.input(bytes, channels: 3, width: area.width, height: area.height))
  }

  func testAquasAnswerIsADistributionOverItsClasses() throws {
    let aqua = LiveAqua(profile: try aquaProfile()) { _ in self.logits("pests", 3) }
    let answer = try UprightImage.of(sharp, side, side) {
      try aqua.classify(
        $0, PixelArea(Box(left: 0, top: 0, right: 0.5, bottom: 0.5), side, side))
    }
    XCTAssertFalse(answer.refused)
    XCTAssertEqual(Set(answer.probabilities.keys), Set(Diagnosis.labels))
    XCTAssertEqual(answer.probabilities.values.reduce(0, +), 1, accuracy: 0.0001)
    let others = Float(Diagnosis.labels.count - 1)
    XCTAssertEqual(
      try XCTUnwrap(answer.probabilities["pests"]), exp(3) / (exp(3) + others), accuracy: 0.0001)
  }
}

/// Android's `LivePipelineTest`: two leaves in a padded detector frame, seen twice.
final class LivePipelineTests: XCTestCase {
  private let tracker = LeafTracker()
  private var ledgers = [Int: EvidenceLedger]()
  private let healthy = Dictionary(
    uniqueKeysWithValues: Diagnosis.labels.map { ($0, Float($0 == "healthy" ? 1 : 0)) })

  private func observe(_ time: Int, closer: Bool) -> [LeafTrack] {
    let letterbox = DetectorMath.letterbox(800, 400, 320)
    let x: Float = closer ? 0.0625 : 0.125
    func box(_ start: Float) -> Box {
      letterbox.restore(start + x, 0.3125, start + 0.5 - x, 0.6875)
    }
    let detections = DetectorMath.nms(
      [
        LeafDetection(box: box(0), score: closer ? 0.8 : 1),
        LeafDetection(box: box(0), score: 0.7),
        LeafDetection(box: box(0.5), score: 0.9),
      ], 0.5, 8)
    let tracks = tracker.update(detections, time)
    for leaf in tracks {
      let ledger = ledgers[leaf.id] ?? EvidenceLedger()
      ledgers[leaf.id] = ledger
      ledger.observe(
        time, healthy, liveQuality(Int(leaf.box.width * 800)), abstained: false,
        embeddingHash: closer ? -1 : 0)
    }
    return tracks
  }

  func testChangingRankCannotSwapTheLeafTheServerConfirms() throws {
    let first = observe(100, closer: false)
    let second = observe(200, closer: true)
    XCTAssertEqual(second.count, 2)
    let left = try XCTUnwrap(second.first { $0.box.left < 0.5 })
    XCTAssertEqual(first.first { $0.box.left < 0.5 }?.id, left.id)
    let right = try XCTUnwrap(second.first { $0.id != left.id })
    let ledger = try XCTUnwrap(ledgers[left.id])
    XCTAssertEqual(ledger.verdict.state, .healthy)
    XCTAssertEqual(ledger.verdict.independentViews, 2)
    XCTAssertFalse(ledger.confirmServer(diseased: true, submittedTimestampMs: 100).serverConfirmed)
    XCTAssertEqual(
      ledger.confirmServer(diseased: true, submittedTimestampMs: 200).state, .diseased)
    XCTAssertEqual(ledgers[right.id]?.verdict.state, .healthy)
  }
}
