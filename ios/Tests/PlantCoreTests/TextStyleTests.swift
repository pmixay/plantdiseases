import Foundation
import XCTest

/// The project's text rules, checked on the Swift sources themselves: UI text has no middle
/// dot, bullet, em dash or en dash, and text is never greyed out.
final class TextStyleTests: XCTestCase {
  private func sources() throws -> [(name: String, lines: [String])] {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var found = [(name: String, lines: [String])]()
    for folder in ["App", "Sources/PlantCore"] {
      let directory = root.appendingPathComponent(folder)
      let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
      while let file = walker?.nextObject() as? URL {
        guard file.pathExtension == "swift" else { continue }
        let text = try String(contentsOf: file, encoding: .utf8)
        found.append((folder + "/" + file.lastPathComponent, text.components(separatedBy: "\n")))
      }
    }
    XCTAssertGreaterThan(found.count, 10, "the sources were not found from \(root.path)")
    return found
  }

  /// The parts of a line that are inside string literals. Lines of a multi-line literal
  /// count whole.
  private func literals(_ lines: [String]) -> [(line: Int, text: String)] {
    var result = [(line: Int, text: String)]()
    var block = false
    for (index, line) in lines.enumerated() {
      let fences = line.components(separatedBy: "\"\"\"").count - 1
      if block || fences > 0 {
        result.append((index + 1, line))
        if fences % 2 == 1 { block.toggle() }
        continue
      }
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
      var inside = false
      var escaped = false
      var current = ""
      for character in line {
        if !inside {
          inside = character == "\""
        } else if escaped {
          escaped = false
          current.append(character)
        } else if character == "\\" {
          escaped = true
        } else if character == "\"" {
          inside = false
          result.append((index + 1, current))
          current = ""
        } else {
          current.append(character)
        }
      }
    }
    return result
  }

  func testNoMiddleDotBulletOrDashInText() throws {
    let banned: [Character] = ["\u{00B7}", "\u{2022}", "\u{2014}", "\u{2013}"]
    for source in try sources() {
      for literal in literals(source.lines) {
        for character in banned where literal.text.contains(character) {
          XCTFail(
            "\(source.name):\(literal.line) has U+\(String(character.unicodeScalars.first!.value, radix: 16)) in UI text: use '-', ',' or ':'"
          )
        }
      }
    }
  }

  func testTextIsNotGreyedOut() throws {
    let banned = [
      ".foregroundStyle(.secondary)", ".foregroundStyle(.tertiary)",
      ".foregroundStyle(.quaternary)", ".foregroundColor(.secondary)",
      ".foregroundColor(.gray)",
    ]
    for source in try sources() {
      for (index, line) in source.lines.enumerated() {
        for pattern in banned where line.contains(pattern) {
          XCTFail("\(source.name):\(index + 1) uses \(pattern): text and icons keep full ink")
        }
      }
    }
  }
}
