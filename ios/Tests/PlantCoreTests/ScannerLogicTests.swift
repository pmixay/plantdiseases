import Foundation
import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class ScannerLogicTests: XCTestCase {
  // MARK: model choice and offline rules (CameraFragment, ModelSelector)

  func testModelChoice() {
    XCTAssertTrue(ScannerModelChoice.runsOnPhone(online: false, aquaInstalled: true))
    XCTAssertFalse(ScannerModelChoice.runsOnPhone(online: false, aquaInstalled: false))
    XCTAssertFalse(ScannerModelChoice.runsOnPhone(online: true, aquaInstalled: true))
  }

  func testOfflineRefusal() {
    XCTAssertNil(ScannerModelChoice.offlineRefusal(online: true, identify: true, aquaInstalled: false))
    XCTAssertNil(ScannerModelChoice.offlineRefusal(online: false, identify: false, aquaInstalled: true))
    XCTAssertEqual(
      ScannerModelChoice.offlineRefusal(online: false, identify: false, aquaInstalled: false),
      "offline_scan_needs_model")
    XCTAssertEqual(
      ScannerModelChoice.offlineRefusal(online: false, identify: true, aquaInstalled: true),
      "offline_action_unavailable")
    XCTAssertEqual(
      ScannerModelChoice.offlineNotice(aquaInstalled: true), "offline_notice_scan_on_device")
    XCTAssertEqual(
      ScannerModelChoice.offlineNotice(aquaInstalled: false), "offline_notice_scan_unavailable")
  }

  func testZoomLabel() {
    XCTAssertEqual(ScannerModelChoice.zoomLabel(1), "1.0x")
    XCTAssertEqual(ScannerModelChoice.zoomLabel(2.04), "2.0x")
    XCTAssertEqual(ScannerModelChoice.zoomLabel(2.36), "2.4x")
  }

  // MARK: analysis failures (AnalysisActivity)

  func testFailureMapping() {
    XCTAssertEqual(AnalysisFailure.of(URLError(.timedOut)), .timeout)
    XCTAssertEqual(AnalysisFailure.of(URLError(.notConnectedToInternet)), .noNetwork)
    XCTAssertEqual(AnalysisFailure.of(APIError.quota), .metered)
    XCTAssertEqual(AnalysisFailure.of(APIError.server(402, "pro_required")), .metered)
    XCTAssertEqual(AnalysisFailure.of(APIError.server(429, "rate_limited")), .busy)
    XCTAssertEqual(AnalysisFailure.of(APIError.server(503)), .starting)
    XCTAssertEqual(AnalysisFailure.of(APIError.server(415)), .unsupportedImage)
    XCTAssertEqual(AnalysisFailure.of(APIError.unavailable), .modelUnavailable)
    XCTAssertEqual(AnalysisFailure.of(APIError.invalid), .untrusted)
    XCTAssertEqual(AnalysisFailure.of(AnalysisImageUnreadable()), .unreadableImage)
    XCTAssertEqual(AnalysisFailure.of(APIError.server(500)), .other)
    XCTAssertNil(AnalysisFailure.metered.resources)
  }

  /// Every name the scanner screens look up exists on Android as a string.
  func testNamesExistOnAndroid() throws {
    let strings = try GeneratedResources.strings()
    let failures: [AnalysisFailure] = [
      .unreadableImage, .timeout, .noNetwork, .busy, .starting, .modelUnavailable,
      .unsupportedImage, .untrusted, .other,
    ]
    var names = failures.compactMap { $0.resources }.flatMap { [$0.title, $0.detail] }
    names += [
      "offline_action_unavailable", "offline_scan_needs_model",
      ScannerModelChoice.offlineNotice(aquaInstalled: true),
      ScannerModelChoice.offlineNotice(aquaInstalled: false),
      "identify_not_a_plant", "identify_shared_budget_exhausted",
      "identify_shared_budget_unavailable", "identify_unavailable", "identify_no_match",
    ]
    for name in names {
      XCTAssertTrue(strings.hasString(name), name)
    }
  }

  // MARK: species identification answer (SpeciesIdentifyActivity)

  func testIdentifyAnswer() {
    var reply = SpeciesIdentification(available: false, results: nil, source: "skipped_nap")
    XCTAssertEqual(SpeciesIdentifyAnswer.of(reply), .status("identify_not_a_plant"))
    reply.source = "budget_exhausted"
    XCTAssertEqual(SpeciesIdentifyAnswer.of(reply), .status("identify_shared_budget_exhausted"))
    reply.source = "plantnet"
    XCTAssertEqual(SpeciesIdentifyAnswer.of(reply), .status("identify_unavailable"))
    reply.available = true
    reply.results = []
    XCTAssertEqual(SpeciesIdentifyAnswer.of(reply), .status("identify_no_match"))
    reply.results = [
      .init(scientific_name: nil, common_names: ["Mystery"], score: 0.99),
      .init(scientific_name: "Ficus elastica", common_names: ["Rubber plant"], score: 0.4),
      .init(scientific_name: "Monstera deliciosa", common_names: [], score: 0.7),
    ]
    XCTAssertEqual(
      SpeciesIdentifyAnswer.of(reply), .species(scientific: "Monstera deliciosa", common: nil))
  }

  // MARK: light meter (LightMeterActivity)

  func testLightGauge() {
    XCTAssertEqual(LightMeterMath.fraction(0), 0)
    XCTAssertEqual(LightMeterMath.fraction(30_000), 1)
    XCTAssertEqual(LightMeterMath.fraction(90_000), 1)
    XCTAssertEqual(LightMeterMath.fraction(1000), log(1001) / log(30_001), accuracy: 1e-9)
    XCTAssertEqual(LightMeterMath.ticks.map(LightMeterMath.tickLabel), ["1", "10", "100", "1k", "10k", "30k"])
  }

  func testLightVerdicts() {
    XCTAssertEqual(LightMeterMath.verdict(999, .general), .dark)
    XCTAssertEqual(LightMeterMath.verdict(1000, .general), .ideal)
    XCTAssertEqual(LightMeterMath.verdict(5000, .general), .ideal)
    XCTAssertEqual(LightMeterMath.verdict(5001, .general), .bright)
    XCTAssertEqual(LightMeterMath.range(.fern), 200...1000)
    XCTAssertEqual(LightMeterMath.type(scientific: "Aloe vera", common: nil), .succulent)
    XCTAssertEqual(LightMeterMath.type(scientific: "Unknown thing", common: "Aloe Vera"), .succulent)
    XCTAssertEqual(LightMeterMath.type(scientific: nil, common: nil), .general)
  }

  func testLightReading() {
    XCTAssertEqual(LightMeterMath.smoothed(previous: 0, sample: 800), 800)
    XCTAssertEqual(LightMeterMath.smoothed(previous: 100, sample: 200), 110, accuracy: 1e-9)
    XCTAssertEqual(LightMeterMath.luxText(999, russian: false), "999")
    XCTAssertEqual(LightMeterMath.luxText(1240, russian: false), "1,240")
    XCTAssertEqual(LightMeterMath.luxText(1_234_567, russian: true), "1\u{00A0}234\u{00A0}567")
    // f/1.8, 1/60 s, ISO 100 (a bright room): 250 * 3.24 * 60 / 100 = 486 lux.
    XCTAssertEqual(
      LightMeterMath.lux(aperture: 1.8, exposureSeconds: 1.0 / 60, iso: 100), 486, accuracy: 0.5)
    // One stop brighter than the exposure aims for doubles the reading.
    XCTAssertEqual(
      LightMeterMath.lux(aperture: 1.8, exposureSeconds: 1.0 / 60, iso: 100, offset: 1), 972,
      accuracy: 1)
    XCTAssertEqual(LightMeterMath.lux(aperture: 0, exposureSeconds: 1, iso: 1), 0)
  }

  // MARK: crop editor (CropImageView)

  private let image = CropFrame(left: 16, top: 16, right: 316, bottom: 416)

  func testFit() {
    let space = CropFrame(left: 0, top: 0, right: 200, bottom: 400)
    let fitted = CropGeometry.fit(imageWidth: 400, imageHeight: 200, into: space)
    XCTAssertEqual(fitted, CropFrame(left: 0, top: 150, right: 200, bottom: 250))
  }

  func testHandles() {
    XCTAssertEqual(CropGeometry.handle(x: 166, y: 18, crop: image), .top)
    XCTAssertEqual(CropGeometry.handle(x: 18, y: 18, crop: image), .topLeft)
    XCTAssertEqual(CropGeometry.handle(x: 310, y: 410, crop: image), .bottomRight)
    XCTAssertEqual(CropGeometry.handle(x: 100, y: 100, crop: image), .interior)
    XCTAssertEqual(CropGeometry.handle(x: 500, y: 500, crop: image), .none)
  }

  func testDragStaysInsideAndAboveMinimum() {
    let corner = CropGeometry.drag(image, .topLeft, dx: 1000, dy: 1000, image: image)
    XCTAssertEqual(corner.width, CropGeometry.minimum, accuracy: 1e-9)
    XCTAssertEqual(corner.height, CropGeometry.minimum, accuracy: 1e-9)
    let outward = CropGeometry.drag(image, .left, dx: -50, dy: 0, image: image)
    XCTAssertEqual(outward.left, image.left)
    var small = CropGeometry.drag(image, .bottomRight, dx: -200, dy: -200, image: image)
    small = CropGeometry.drag(small, .interior, dx: 500, dy: 500, image: image)
    XCTAssertEqual(small.right, image.right)
    XCTAssertEqual(small.bottom, image.bottom)
    XCTAssertEqual(small.width, 100, accuracy: 1e-9)
  }

  func testPixels() {
    let crop = CropFrame(left: 16 + 75, top: 16, right: 316, bottom: 216)
    let px = CropGeometry.pixels(crop, image: image, pixelWidth: 600, pixelHeight: 800)
    XCTAssertEqual(px.x, 150)
    XCTAssertEqual(px.y, 0)
    XCTAssertEqual(px.width, 450)
    XCTAssertEqual(px.height, 400)
  }
}
