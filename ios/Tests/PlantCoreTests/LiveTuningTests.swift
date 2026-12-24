import Foundation
import XCTest

@testable import PlantCore

/// The repository as the live scan tests read it: Android's sources and the test cases both apps
/// replay.
enum LiveSources {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func kotlin(_ name: String) throws -> String {
    try String(
      contentsOf: root.appendingPathComponent(
        "android/app/src/main/java/com/plantdiseases/app/util/live/\(name).kt"), encoding: .utf8)
  }

  static func cases<Fixture: Decodable>(_ name: String) throws -> Fixture {
    let file = root.appendingPathComponent("android/app/src/test/resources/\(name).json")
    return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
  }

  /// The groups of every match of `pattern`.
  static func matches(_ pattern: String, in text: String) throws -> [[String]] {
    let search = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    return search.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
      (1..<match.numberOfRanges).map { group in
        Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
      }
    }
  }
}

/// `LiveTuning.kt` and `LiveTuning.swift` hold the same names and the same values. The two files
/// are compared as text, so a constant missing on either side fails too.
final class LiveTuningTests: XCTestCase {
  func testEveryNumberIsAndroids() throws {
    let kotlin = try LiveSources.kotlin("LiveTuning")
    let swift = try String(
      contentsOf: LiveSources.root.appendingPathComponent(
        "ios/Sources/PlantCore/LiveTuning.swift"), encoding: .utf8)
    let theirs = try values(#"^\s*const val (\w+)(?:: \w+)? = ([\d_.]+)[fL]?\s*$"#, kotlin)
    let ours = try values(#"^\s*static let (\w+)(?:: Float)? = ([\d_.]+)\s*$"#, swift)
    // Nothing escaped the patterns.
    XCTAssertEqual(theirs.count, kotlin.components(separatedBy: " val ").count - 1)
    XCTAssertEqual(ours.count, swift.components(separatedBy: "static let ").count - 1)
    XCTAssertGreaterThan(theirs.count, 30)
    XCTAssertEqual(ours, theirs)
  }

  /// A Kotlin `Float` is a Swift `Float`, or a comparison would use another precision.
  func testFractionsAreFloats() throws {
    let kotlin = try LiveSources.kotlin("LiveTuning")
    let swift = try String(
      contentsOf: LiveSources.root.appendingPathComponent(
        "ios/Sources/PlantCore/LiveTuning.swift"), encoding: .utf8)
    let theirs = try LiveSources.matches(#"const val (\w+)(?:: \w+)? = [\d_.]+f"#, in: kotlin)
    let ours = try LiveSources.matches(#"static let (\w+): Float"#, in: swift)
    XCTAssertEqual(ours.map { $0[0] }, theirs.map { $0[0] })
  }

  private func values(_ pattern: String, _ text: String) throws -> [String: Double] {
    var found = [String: Double]()
    for match in try LiveSources.matches(pattern, in: text) {
      found[match[0]] = try XCTUnwrap(Double(match[1].replacingOccurrences(of: "_", with: "")))
    }
    return found
  }
}
