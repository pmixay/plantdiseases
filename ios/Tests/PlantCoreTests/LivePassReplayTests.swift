import Foundation
import XCTest

@testable import PlantCore

/// Whole synthetic passes. Android replays the same file (`LivePassReplayTest`), so both apps
/// have to decide alike.
final class LivePassReplayTests: XCTestCase {
  private struct Passes: Decodable { let cases: [Case] }

  private struct Case: Decodable {
    let name: String
    let inspections: Int
    let taps: [Tap]
    let leaves: [Leaf]
    let updates: [Updates]
    let expected: Expected
  }

  private struct Tap: Decodable {
    let t: Int
    let id: Int
  }

  private struct Leaf: Decodable {
    let name: String
    let states: [State]

    /// A state holds until the next one starts.
    func at(_ time: Int) throws -> State { try XCTUnwrap(states.last { $0.from <= time }) }
  }

  private struct State: Decodable {
    let from: Int
    let box: [Float]
    let side: Int
    let blur: Double
    let light: Float
    let abstained: Bool
    let probs: [String: Float]
    let hash: Int64
    let pose: [Float]?

    var area: Box { Box(left: box[0], top: box[1], right: box[2], bottom: box[3]) }
    var look: LeafObservation {
      LeafObservation(
        quality: Quality(cropShortSidePx: side, blurVariance: blur, exposure: light),
        probabilities: probs, abstained: abstained, appearance: hash,
        pose: pose.map {
          LeafPose(azimuthDegrees: $0[0], distanceMeters: $0[2], elevationDegrees: $0[1])
        })
    }
  }

  private struct Updates: Decodable {
    let from: Int
    let to: Int
    let every: Int
    let visible: [String]
    let sector: Int?
  }

  private struct Photo: Decodable, Equatable {
    let id: Int
    let view: Int
    let t: Int
    let band: Int?
  }

  private struct Expected: Decodable, Equatable {
    let end_ms: Int
    let end_reason: String
    let target: Int
    let finished: Int
    let scan_type: ScanType
    let settled_ms: [String: Int]
    let skipped: [Int]
    let selected: [Photo]
  }

  private func replay(_ pass: LivePass, _ test: Case) throws -> Expected? {
    pass.inspections = test.inspections
    var settled = [String: Int]()
    var skipped = Set<Int>()
    var taps = test.taps[...]
    for part in test.updates {
      for time in stride(from: part.from, through: part.to, by: part.every) {
        while let tap = taps.first, tap.t <= time {
          pass.lock(tap.id)
          taps.removeFirst()
        }
        let leaves = try part.visible.map { name in
          try XCTUnwrap(test.leaves.first { $0.name == name }).at(time)
        }
        // The photo carries the time of its update, so the selection can be told apart.
        let frame = pass.observe(
          leaves.map { LeafDetection(box: $0.area, score: 1) }, time, sector: part.sector,
          inspect: { track in leaves.first { $0.area == track.box }!.look },
          encode: { Data(String(time).utf8) })
        for leaf in frame.leaves {
          if leaf.settled && settled[String(leaf.id)] == nil { settled[String(leaf.id)] = time }
          if leaf.skipped { skipped.insert(leaf.id) } else { skipped.remove(leaf.id) }
        }
        guard let reason = frame.endReason else { continue }
        let end = pass.finish(LiveSessionReport.sample(elapsed: time), reason)
        XCTAssertEqual(end.report.skipped, skipped.count, test.name)
        XCTAssertEqual(end.report.end_reason, reason.rawValue, test.name)
        XCTAssertEqual(end.frames.map(\.view), end.frames.map(\.view).sorted(), test.name)
        XCTAssertLessThanOrEqual(end.frames.count, 8, test.name)
        let photos = end.frames.map { photo in
          Photo(
            id: photo.leaf, view: photo.view, t: Int(String(decoding: photo.jpeg, as: UTF8.self))!,
            band: photo.band)
        }
        return Expected(
          end_ms: time, end_reason: reason.rawValue.uppercased(), target: frame.target,
          finished: frame.finishedLeaves, scan_type: frame.scanType, settled_ms: settled,
          skipped: skipped.sorted(),
          selected: photos.sorted { ($0.view, $0.id) < ($1.view, $1.id) })
      }
    }
    return nil
  }

  func testEverySyntheticPassEndsAsTheRulesSay() throws {
    let passes: Passes = try LiveSources.cases("live_pass")
    XCTAssertGreaterThanOrEqual(passes.cases.count, 10)
    for test in passes.cases {
      XCTAssertEqual(try replay(LivePass(), test), test.expected, test.name)
    }
  }
}

extension LiveSessionReport {
  static func sample(elapsed: Int = 1_000, frames: Int = 1) -> LiveSessionReport {
    LiveSessionReport(
      device_model: "test", elapsed_ms: elapsed, frames: frames, mean_analysis_ms: 0,
      thermal_status: 0)
  }
}
