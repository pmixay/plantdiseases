import Foundation
import XCTest

@testable import PlantCore

/// Android's `LiveSessionReportTest`.
final class LiveReportTests: XCTestCase {
  private func written(_ report: LiveSessionReport) throws -> [String: Any] {
    let data = try XCTUnwrap(report.json())
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  /// The keys Android writes: the constructor's, and the computed ones in the body.
  private func androidKeys(_ type: String, end: String) throws -> Set<String> {
    let kotlin = try LiveSources.kotlin("LiveSessionReport")
    let parts = kotlin.components(separatedBy: "class \(type)(")
    let body = try XCTUnwrap(parts.last?.components(separatedBy: end).first)
    let names = try LiveSources.matches(
      #"(?:@SerialName\("([a-z0-9_]+)"\)\s+)?val (\w+):"#, in: body)
    return Set(names.map { $0[0].isEmpty ? $0[1] : $0[0] })
  }

  func testTheReportHasExactlyAndroidsKeysEvenWithoutValues() throws {
    let base = LiveSessionReport.sample(elapsed: 0, frames: 1)
    let json = try written(base)
    let android = try androidKeys("LiveSessionReport", end: "\n}")
    XCTAssertGreaterThan(android.count, 50)
    XCTAssertEqual(Set(json.keys), android)
    for key in ["model_version", "sample_target", "end_reason", "thermal_start", "input_size"] {
      XCTAssertTrue(json[key] is NSNull, key)
    }
    XCTAssertEqual(json["fps"] as? Double, 0)
    XCTAssertEqual(json["inference"] as? Bool, false)
    XCTAssertEqual((json["tracks"] as? [Any])?.count, 0)
    XCTAssertEqual(json["scan_type"] as? String, "LEAF_BY_LEAF")
  }

  func testTheAppliedTrackTemperatureIsAlwaysWrittenAsANumber() throws {
    var report = LiveSessionReport.sample(elapsed: 0, frames: 1)
    XCTAssertEqual(try written(report)["track_temperature"] as? Double, 1)
    report.track_temperature = 1.3
    let text = try XCTUnwrap(report.json().map { String(decoding: $0, as: UTF8.self) })
    XCTAssertTrue(text.contains("\"track_temperature\":1.3"), text)
  }

  private var session: LiveSessionReport {
    var report = LiveSessionReport.sample(elapsed: 1000, frames: 6)
    let track = LiveTrackReport(
      id: 1, views: 2, probabilities: ["healthy": 0.98, "pests": 0.02], state: .healthy)
    var other = track
    other.id = 2
    report.input_size = 320
    report.total_tracks = 2
    report.detector_frames = 4
    report.views_per_track = [0, 0, 2, 0, 0]
    report.scan_type = .sample
    report.sample_target = 12
    report.tracks = [track, other]
    return report
  }

  func testTheComputedNumbers() throws {
    let json = try written(session)
    XCTAssertEqual(json["fps"] as? Double, 5)
    XCTAssertEqual(json["achieved_fps"] as? Double, 5)
    XCTAssertEqual(json["new_ids_per_frame"] as? Double, 0.5)
    XCTAssertEqual(json["inference"] as? Bool, true)
    XCTAssertEqual(json["views_per_track"] as? [Int], [0, 0, 2, 0, 0])
    XCTAssertEqual(json["scan_type"] as? String, "SAMPLE")
    XCTAssertEqual(json["sample_target"] as? Int, 12)
  }

  func testTheReviewAddsTheServersAnswersAndKeepsTheOriginalVotes() throws {
    let outcome = LiveReviewOutcome(
      frontierStatus: "ran", confirmed: [1: "pests"], audits: [1, 2], rechecked: [1])
    let report = session.reviewed(outcome)
    let json = try written(report)
    XCTAssertEqual(json["frontier_status"] as? String, "ran")
    let tracks = try XCTUnwrap(json["tracks"] as? [[String: Any]])
    XCTAssertEqual(Set(tracks[0].keys), try androidKeys("LiveTrackReport", end: "\n)"))
    XCTAssertEqual(tracks[0]["confirmed_class"] as? String, "pests")
    XCTAssertTrue(tracks[1]["confirmed_class"] is NSNull)
    XCTAssertEqual(tracks.map { $0["audit"] as? Bool }, [true, true])
    XCTAssertEqual(tracks.map { $0["frontier"] as? Bool }, [true, false])
    XCTAssertEqual(tracks.map { $0["state"] as? String }, ["HEALTHY", "HEALTHY"])
    XCTAssertEqual(report.tracks.map(\.probabilities), session.tracks.map(\.probabilities))
  }
}

/// Android's `SpeedTest`.
final class LiveSpeedTests: XCTestCase {
  func testOneCoreIsLeftForTheCameraAndTheScreen() {
    XCTAssertEqual([1, 2, 3, 4, 6, 8].map(CpuThreadRule.choose), [1, 2, 2, 3, 4, 4])
  }

  func testOnlyAHotPhoneSlowsDown() {
    XCTAssertEqual(
      [nil, 0.1, 0.849, 0.85, 0.9, 0.95, 1.1].map(FramePace.intervalMs),
      [66, 66, 66, 125, 125, 200, 200])
    XCTAssertEqual(
      (0...3).map { FramePace.intervalMs(FramePace.headroom(thermalState: $0)) },
      [66, 125, 200, 200])
  }

  func testThermalReadingsArePacedAndSurviveNan() {
    var readings: [Float?] = [0.4, .nan, 0.7, nil]
    var sampler = ThermalSampler { readings.removeFirst() }
    XCTAssertEqual(sampler.at(0), 0.4)
    XCTAssertEqual(sampler.at(9_999), 0.4)
    XCTAssertEqual(readings.count, 3)
    XCTAssertEqual(sampler.at(10_000), 0.4)
    XCTAssertEqual(sampler.at(20_000), 0.7)
    XCTAssertEqual(sampler.at(30_000), 0.7)
    XCTAssertEqual(sampler.first, 0.4)
    XCTAssertEqual(sampler.latest, 0.7)
  }

  func testAggregatesMeanAndP90() {
    let samples = TimingSamples()
    XCTAssertEqual(samples.aggregate(), StageAggregate())
    for ms in [1, 2, 3, 4, 10] { samples.add(nanos: ms * 1_000_000) }
    XCTAssertEqual(samples.aggregate(), StageAggregate(meanMs: 4, p90Ms: 10, count: 5))
  }

  func testALongPassKeepsTheWholeMeanAndRefreshesTheCachedSummary() {
    let samples = TimingSamples()
    for _ in 0..<5_000 { samples.add(nanos: 1_000_000) }
    XCTAssertEqual(samples.aggregate(), StageAggregate(meanMs: 1, p90Ms: 1, count: 5_000))
    samples.add(nanos: 5_002_000_000)
    samples.add(nanos: -1)
    XCTAssertEqual(samples.aggregate(), StageAggregate(meanMs: 2, p90Ms: 1, count: 5_001))
  }
}
