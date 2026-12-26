import Foundation
import XCTest

@testable import PlantCore

#if canImport(FoundationXML)
  import FoundationXML
#endif

/// The generated resources (`android_resources.py` run once into a temporary folder) and the
/// lookups in `AndroidStrings`.
enum GeneratedResources {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let ios = root.appendingPathComponent("ios")
  static let res = root.appendingPathComponent("android/app/src/main/res")

  /// The folder the generator wrote, or the reason it failed.
  static let output: Result<URL, Error> = {
    do {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("android-resources-" + UUID().uuidString)
      let process = Process()
      let errors = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = [
        "python3", ios.appendingPathComponent("android_resources.py").path, folder.path,
      ]
      process.standardError = errors
      try process.run()
      let message = errors.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw NSError(
          domain: "android_resources", code: Int(process.terminationStatus),
          userInfo: [NSLocalizedDescriptionKey: String(decoding: message, as: UTF8.self)])
      }
      return .success(folder)
    } catch {
      return .failure(error)
    }
  }()

  static func folder() throws -> URL { try output.get() }
  static var catalog: URL { get throws { try folder().appendingPathComponent("Android.xcassets") } }

  static func strings() throws -> AndroidStrings {
    let url = try folder().appendingPathComponent("AndroidStrings.json")
    return try XCTUnwrap(AndroidStrings(contentsOf: url))
  }

  static func json(_ url: URL) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    return try XCTUnwrap(object as? [String: Any])
  }

  /// The names of the entries of the catalog with the given extension.
  static func names(_ ext: String) throws -> Set<String> {
    let entries = try FileManager.default.contentsOfDirectory(atPath: try catalog.path)
    return Set(entries.filter { $0.hasSuffix("." + ext) }.map { String($0.dropLast(ext.count + 1)) })
  }

  /// One vector drawable, given as XML, converted by the generator's own `Converter` as a
  /// template icon: for a feature no Android drawable uses today.
  static func templateSVG(_ vector: String) throws -> String {
    let script = """
      import sys, xml.etree.ElementTree as ET
      sys.path.insert(0, sys.argv[1])
      import android_resources as a
      palette = a.Palette(a.read_colors("values"))
      sys.stdout.write(a.Converter("probe", ET.fromstring(sys.argv[2]), palette, True).svg())
      """
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-B", "-c", script, ios.path, vector]
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return String(decoding: data, as: UTF8.self)
  }
}

final class AndroidFormatTests: XCTestCase {
  private func f(_ pattern: String, _ args: Any...) -> String {
    AndroidStrings.format(pattern, args)
  }

  func testSequentialAndPositional() {
    XCTAssertEqual(f("%s and %s", "a", "b"), "a and b")
    XCTAssertEqual(f("%d of %d", 3, 5), "3 of 5")
    XCTAssertEqual(f("%2$s %1$s", "a", "b"), "b a")
    XCTAssertEqual(f("%1$s, %2$d", "x", 7), "x, 7")
    XCTAssertEqual(f("%1$s %1$s", "echo"), "echo echo")
  }

  func testMixedCountsIndependently() {
    // Java: explicit indexes do not move the sequential counter.
    XCTAssertEqual(f("%2$s %s %s", "a", "b"), "b a b")
    XCTAssertEqual(f("%s %1$s %s", "a", "b"), "a a b")
  }

  func testWidthAndZeroPadding() {
    XCTAssertEqual(f("%02d:%02d", 5, 7), "05:07")
    XCTAssertEqual(f("%1$02d.%2$02d", 3, 14), "03.14")
    XCTAssertEqual(f("%3$02d", 1, 2, 9), "09")
    XCTAssertEqual(f("%5d|", 42), "   42|")
    XCTAssertEqual(f("%-5d|", 42), "42   |")
    XCTAssertEqual(f("%05d", -42), "-0042")
    XCTAssertEqual(f("%02d", 123), "123")
    XCTAssertEqual(f("%4s|", "ab"), "  ab|")
  }

  func testFloatsHexAndUppercase() {
    XCTAssertEqual(f("%.1f", 1.26), "1.3")
    XCTAssertEqual(f("%1$.1f %2$.2f", 3.14159, 2.0), "3.1 2.00")
    XCTAssertEqual(f("%.1f", 2), "2.0")
    XCTAssertEqual(f("%x %X", 255, 255), "ff FF")
    XCTAssertEqual(f("%S", "plant"), "PLANT")
  }

  func testPercentAndNewline() {
    XCTAssertEqual(f("%d%%", 50), "50%")
    XCTAssertEqual(f("100%%"), "100%")
    XCTAssertEqual(f("a%nb"), "a\nb")
  }

  func testIntegerTypes() {
    XCTAssertEqual(f("%d", UInt8(7)), "7")
    XCTAssertEqual(f("%d", Int64(-3)), "-3")
    XCTAssertEqual(f("%d", UInt(12)), "12")
    XCTAssertEqual(f("%s", 42), "42")
    XCTAssertEqual(f("%s", Optional("x") as Any), "Optional(\"x\")")
  }

  func testMissingOrWrongArgumentsStayInPlace() {
    XCTAssertEqual(f("%s %s", "a"), "a %s")
    XCTAssertEqual(f("%2$d", ""), "%2$d")
    XCTAssertEqual(f("%d"), "%d")
    XCTAssertEqual(f("%d", "text"), "%d")
    XCTAssertEqual(f("%1$s %3$s", "a", "b"), "a %3$s")
  }

  func testLiteralPercentSignsSurvive() {
    // Guide texts say "70% alcohol" and "40-65%": no specifier, so no argument is taken.
    XCTAssertEqual(f("70% alcohol, 40-65%\nend", 1), "70% alcohol, 40-65%\nend")
    XCTAssertEqual(f("50%", 1), "50%")
    XCTAssertEqual(f("%", 1), "%")
    XCTAssertEqual(f("%.", 1), "%.")
    XCTAssertEqual(f("%q %d", 1), "%q 1")
  }

  func testCategories() {
    let russian: [(Int, String)] = [
      (0, "many"), (1, "one"), (2, "few"), (3, "few"), (4, "few"), (5, "many"),
      (11, "many"), (12, "many"), (14, "many"), (21, "one"), (22, "few"), (25, "many"),
      (101, "one"), (111, "many"), (112, "many"), (-1, "one"), (-22, "few"),
    ]
    for (count, expected) in russian {
      XCTAssertEqual(AndroidStrings.category(count, russian: true), expected, "ru \(count)")
    }
    XCTAssertEqual(AndroidStrings.category(0, russian: false), "other")
    XCTAssertEqual(AndroidStrings.category(1, russian: false), "one")
    XCTAssertEqual(AndroidStrings.category(2, russian: false), "other")
    XCTAssertEqual(AndroidStrings.category(-1, russian: false), "one")
  }
}

final class AndroidResourcesTests: XCTestCase {
  func testStringsInBothLanguages() throws {
    let s = try GeneratedResources.strings()
    // An apostrophe escape.
    XCTAssertEqual(
      s.text("identify_unavailable", russian: false),
      "Species identification isn't available on this server right now.")
    XCTAssertEqual(
      s.text("identify_unavailable", russian: true),
      "Определение вида сейчас недоступно на этом сервере.")
    // Escaped quotes and a newline escape.
    let guide = s.text("guide_healthy_content", russian: false)
    XCTAssertTrue(guide.hasPrefix("A healthy plant is your baseline - knowing what \"good\" looks like"))
    XCTAssertTrue(guide.contains("\n\nSIGNS OF A HEALTHY PLANT:\n"))
    XCTAssertTrue(s.text("guide_healthy_content", russian: true).contains("«норма»"))
    // Format arguments.
    XCTAssertEqual(s.text("confidence_format", russian: false, [80]), "80%")
    XCTAssertEqual(
      s.text("plant_health_header_score", russian: true, ["Хорошо", 90]), "Здоровье: Хорошо, 90%")
    XCTAssertEqual(s.text("app_name", russian: true), "PlantDiseases")
    // A name Android lacks answers itself.
    XCTAssertEqual(s.text("no_such_text", russian: false), "no_such_text")
    XCTAssertEqual(s.quantity("no_such_plural", 2, russian: true), "no_such_plural")
    XCTAssertEqual(s.list("no_such_array", russian: false), [])
  }

  func testUntranslatableStringsFallBackToEnglish() throws {
    let s = try GeneratedResources.strings()
    XCTAssertEqual(
      s.text("consent_privacy_url", russian: true), s.text("consent_privacy_url", russian: false))
    XCTAssertEqual(s.text("privacy_lang_ru", russian: true), "RU")
  }

  func testPlurals() throws {
    let s = try GeneratedResources.strings()
    let en: [(Int, String)] = [(0, "0 tasks"), (1, "1 task"), (2, "2 tasks"), (21, "21 tasks")]
    for (count, expected) in en {
      XCTAssertEqual(s.quantity("care_tasks_count", count, russian: false, [count]), expected)
    }
    let ru: [(Int, String)] = [
      (0, "0 задач"), (1, "1 задача"), (2, "2 задачи"), (5, "5 задач"), (11, "11 задач"),
      (21, "21 задача"), (22, "22 задачи"), (112, "112 задач"),
    ]
    for (count, expected) in ru {
      XCTAssertEqual(s.quantity("care_tasks_count", count, russian: true, [count]), expected)
    }
    XCTAssertEqual(
      s.quantity("care_reminder_rescheduled", 3, russian: true, [3]),
      "Записано - следующее напоминание через 3 дня")
  }

  func testArray() throws {
    let s = try GeneratedResources.strings()
    XCTAssertEqual(s.list("weekday_initials", russian: false), ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"])
    XCTAssertEqual(s.list("weekday_initials", russian: true), ["Вс", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб"])
    XCTAssertTrue(s.has("weekday_initials"))
    XCTAssertTrue(s.has("care_tasks_count"))
    XCTAssertTrue(s.has("app_name"))
    XCTAssertFalse(s.has("no_such_text"))
  }

  func testBothLanguagesHaveTheSameNames() throws {
    let s = try GeneratedResources.strings()
    XCTAssertEqual(Set(s.en.strings.keys), Set(s.ru.strings.keys))
    XCTAssertEqual(Set(s.en.plurals.keys), Set(s.ru.plurals.keys))
    XCTAssertEqual(Set(s.en.arrays.keys), Set(s.ru.arrays.keys))
    for (name, items) in s.en.arrays {
      XCTAssertEqual(items.count, s.ru.arrays[name]?.count, "array \(name)")
    }
    XCTAssertGreaterThan(s.en.strings.count, 1000)
  }

  private func allTexts(_ s: AndroidStrings) -> [(name: String, text: String)] {
    var all = [(name: String, text: String)]()
    for table in [s.en, s.ru] {
      for (name, text) in table.strings { all.append((name, text)) }
      for (name, forms) in table.plurals {
        for (quantity, text) in forms { all.append(("\(name)/\(quantity)", text)) }
      }
      for (name, items) in table.arrays {
        for (index, text) in items.enumerated() { all.append(("\(name)[\(index)]", text)) }
      }
    }
    return all
  }

  func testNoEscapeOrMarkupLeftInAnyValue() throws {
    let tag = try NSRegularExpression(pattern: "</?[A-Za-z][^>]*>")
    for (name, text) in allTexts(try GeneratedResources.strings()) {
      XCTAssertFalse(text.contains("\\"), "\(name) still has a backslash: \(text)")
      let range = NSRange(text.startIndex..., in: text)
      XCTAssertNil(tag.firstMatch(in: text, range: range), "\(name) still has a tag: \(text)")
      XCTAssertFalse(text.contains("@string/"), "\(name) is an unresolved reference")
    }
  }

  func testEverySpecifierIsConsumable() throws {
    // Enough numeric arguments for every position: %s takes a number as well as %d does.
    let args: [Any] = Array(1...12).map { $0 as Any }
    let specifier = try NSRegularExpression(pattern: "%(\\d+\\$)?[-0]*\\d*(\\.\\d+)?[sSdxXf]")
    for (name, text) in allTexts(try GeneratedResources.strings()) {
      let formatted = AndroidStrings.format(text, args)
      let range = NSRange(formatted.startIndex..., in: formatted)
      XCTAssertNil(
        specifier.firstMatch(in: formatted, range: range),
        "\(name) keeps a specifier after formatting: \(formatted)")
    }
  }

  // MARK: colours

  private func colorComponents(_ name: String, dark: Bool) throws -> [String: String] {
    let url = try GeneratedResources.catalog
      .appendingPathComponent("color_\(name).colorset/Contents.json")
    let json = try GeneratedResources.json(url)
    let entries = try XCTUnwrap(json["colors"] as? [[String: Any]])
    let entry = try XCTUnwrap(
      entries.first { ($0["appearances"] != nil) == dark }, "\(name): no \(dark ? "dark" : "light") entry")
    let color = try XCTUnwrap(entry["color"] as? [String: Any])
    XCTAssertEqual(color["color-space"] as? String, "srgb")
    return try XCTUnwrap(color["components"] as? [String: String])
  }

  func testColours() throws {
    let light = try colorComponents("primary", dark: false)
    XCTAssertEqual([light["red"], light["green"], light["blue"]], ["0x16", "0xA3", "0x4A"])
    XCTAssertEqual(light["alpha"], "1.000")
    let dark = try colorComponents("primary", dark: true)
    XCTAssertEqual([dark["red"], dark["green"], dark["blue"]], ["0x4A", "0xDE", "0x80"])
    // #A6FFFFFF: alpha first.
    let glass = try colorComponents("glass_white_soft", dark: false)
    XCTAssertEqual([glass["red"], glass["green"], glass["blue"]], ["0xFF", "0xFF", "0xFF"])
    XCTAssertEqual(glass["alpha"], "0.651")
    // @color/on_surface, in each appearance.
    let titleLight = try colorComponents("toolbar_title", dark: false)
    XCTAssertEqual([titleLight["red"], titleLight["green"], titleLight["blue"]], ["0x05", "0x2E", "0x16"])
    let titleDark = try colorComponents("toolbar_title", dark: true)
    XCTAssertEqual([titleDark["red"], titleDark["green"], titleDark["blue"]], ["0xF0", "0xFD", "0xF4"])
  }

  func testEveryColourHasASet() throws {
    var names = Set<String>()
    let regex = try NSRegularExpression(pattern: "<color\\s+name=\"(\\w+)\"")
    for folder in ["values"] {
      let dir = GeneratedResources.res.appendingPathComponent(folder)
      for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasSuffix(".xml") {
        let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
          names.insert(String(text[Range(match.range(at: 1), in: text)!]))
        }
      }
    }
    let sets = try GeneratedResources.names("colorset")
    XCTAssertEqual(Set(names.map { "color_" + $0 }), sets)
  }

  // MARK: icons

  /// The vector drawables of the Android app, found by their root element.
  private func vectorDrawables() throws -> Set<String> {
    let dir = GeneratedResources.res.appendingPathComponent("drawable")
    var found = Set<String>()
    for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasSuffix(".xml") {
      var text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
      for pattern in ["<!--.*?-->", "<\\?xml[^>]*\\?>"] {
        let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        text = regex.stringByReplacingMatches(
          in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
      }
      if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<vector") {
        found.insert(String(file.dropLast(4)))
      }
    }
    found.remove("ic_launcher_foreground")
    return found
  }

  /// Parses an SVG and reports its root element and `viewBox`.
  private final class SVGProbe: NSObject, XMLParserDelegate {
    var root: String?
    var viewBox: String?
    func parser(
      _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      if root == nil {
        root = name
        viewBox = attributes["viewBox"]
      }
    }
  }

  private func intent(_ set: String) throws -> String {
    let url = try GeneratedResources.catalog.appendingPathComponent("\(set).imageset/Contents.json")
    let properties = try XCTUnwrap(try GeneratedResources.json(url)["properties"] as? [String: Any])
    XCTAssertEqual(properties["preserves-vector-representation"] as? Bool, true)
    return try XCTUnwrap(properties["template-rendering-intent"] as? String)
  }

  func testEveryVectorDrawableHasAWellFormedImageSet() throws {
    let drawables = try vectorDrawables()
    XCTAssertGreaterThan(drawables.count, 50)
    XCTAssertEqual(try GeneratedResources.names("imageset"), drawables)
    let catalog = try GeneratedResources.catalog
    for name in drawables.sorted() {
      let folder = catalog.appendingPathComponent("\(name).imageset")
      var files = [folder.appendingPathComponent("\(name).svg")]
      let dark = folder.appendingPathComponent("\(name)-dark.svg")
      if FileManager.default.fileExists(atPath: dark.path) { files.append(dark) }
      for file in files {
        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        let probe = SVGProbe()
        let parser = XMLParser(data: data)
        parser.delegate = probe
        XCTAssertTrue(parser.parse(), "\(file.lastPathComponent) is not well-formed XML")
        XCTAssertEqual(probe.root, "svg", file.lastPathComponent)
        XCTAssertNotNil(probe.viewBox, "\(file.lastPathComponent) has no viewBox")
        XCTAssertFalse(text.contains("android:"), "\(file.lastPathComponent) keeps an android: name")
        XCTAssertFalse(text.contains("@color"), "\(file.lastPathComponent) keeps a @color reference")
        XCTAssertFalse(text.contains("?attr"), "\(file.lastPathComponent) keeps a theme attribute")
      }
      let meta = try GeneratedResources.json(folder.appendingPathComponent("Contents.json"))
      let images = try XCTUnwrap(meta["images"] as? [[String: Any]])
      XCTAssertEqual(images.count, files.count, name)
      XCTAssertTrue(["template", "original"].contains(try intent(name)), name)
    }
  }

  func testTemplateAndOriginalIcons() throws {
    XCTAssertEqual(try intent("ic_add"), "template")
    XCTAssertEqual(try intent("ic_watering"), "template")
    XCTAssertEqual(try intent("ic_flag_ru"), "original")
    XCTAssertEqual(try intent("ic_yandex_id"), "original")
    XCTAssertEqual(try intent("ic_disease_blight"), "original")
    // A one-ink icon is drawn in black, whatever colour Android gave it.
    let svg = try String(
      contentsOf: GeneratedResources.catalog.appendingPathComponent("ic_add.imageset/ic_add.svg"),
      encoding: .utf8)
    XCTAssertTrue(svg.contains("#000000"))
  }

  func testIllustrationsHaveDarkVariants() throws {
    let catalog = try GeneratedResources.catalog
    for name in ["illustration_empty_garden", "illustration_empty_reminders", "illustration_empty_scans"] {
      let folder = catalog.appendingPathComponent("\(name).imageset")
      XCTAssertEqual(try intent(name), "original")
      XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(name)-dark.svg").path))
      let meta = try GeneratedResources.json(folder.appendingPathComponent("Contents.json"))
      let images = try XCTUnwrap(meta["images"] as? [[String: Any]])
      let dark = images.filter { $0["appearances"] != nil }
      XCTAssertEqual(dark.count, 1, name)
      XCTAssertEqual(dark.first?["filename"] as? String, "\(name)-dark.svg")
    }
  }

  func testRotatedGroupAndEvenOddAndStrokes() throws {
    let catalog = try GeneratedResources.catalog
    // No drawable rotates a group today, so the generator converts one made up here.
    let rotated = try GeneratedResources.templateSVG(
      """
      <vector xmlns:android="http://schemas.android.com/apk/res/android"
        android:width="24dp" android:height="24dp"
        android:viewportWidth="40" android:viewportHeight="40">
        <group android:rotation="-20" android:pivotX="20" android:pivotY="33">
          <path android:strokeColor="#000000" android:strokeWidth="2"
            android:strokeLineCap="round" android:pathData="M10,10L30,30" />
        </group>
      </vector>
      """)
    XCTAssertTrue(rotated.contains("translate(20 33) rotate(-20) translate(-20 -33)"))
    let leo = try String(
      contentsOf: catalog.appendingPathComponent("ic_zodiac_leo.imageset/ic_zodiac_leo.svg"),
      encoding: .utf8)
    XCTAssertTrue(leo.contains("stroke-linecap=\"round\""))
    let offline = try String(
      contentsOf: catalog.appendingPathComponent("ic_offline.imageset/ic_offline.svg"),
      encoding: .utf8)
    XCTAssertTrue(offline.contains("fill-rule=\"evenodd\""))
  }

  func testGeneratorIsDeterministic() throws {
    let first = try GeneratedResources.folder()
    let second = FileManager.default.temporaryDirectory
      .appendingPathComponent("android-resources-" + UUID().uuidString)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "python3", GeneratedResources.ios.appendingPathComponent("android_resources.py").path, second.path,
    ]
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    func listing(_ folder: URL) throws -> [String: Data] {
      var all = [String: Data]()
      let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
      while let file = walker?.nextObject() as? URL {
        guard (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
        // Keyed by the path below the folder. Not by cutting the folder's length off the
        // front: on a Mac the walker answers /private/var/... for a folder asked as /var/...
        let parts = file.pathComponents
        guard let root = parts.lastIndex(of: folder.lastPathComponent) else { continue }
        all[parts[(root + 1)...].joined(separator: "/")] = try Data(contentsOf: file)
      }
      return all
    }
    XCTAssertEqual(try listing(first), try listing(second))
  }
}

// MARK: - names used by the screens

/// What the Android resources hold, by kind.
struct KnownResourceNames {
  var strings = Set<String>()
  var plurals = Set<String>()
  var arrays = Set<String>()
  var images = Set<String>()
  var colors = Set<String>()
}

/// Finds the literal names the screens pass to the bridge and reports the ones Android does
/// not have, or has as another kind.
enum ResourceNameScan {
  private static let calls: [(kind: String, pattern: String)] = [
    ("r", "\\.r\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
    ("rq", "\\.rq\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
    ("ra", "\\.ra\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
    ("Icon", "\\bIcon\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
    ("Image", "\\bImage\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
    ("tone", "\\btone\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\""),
  ]

  /// One message per bad name, "file:line: ...". A first argument that is not a plain string
  /// literal (a variable, an interpolation) is ignored, and so is a commented line.
  static func problems(in source: String, file: String, known: KnownResourceNames) -> [String] {
    var found = [String]()
    let lines = source.components(separatedBy: "\n")
    for (index, line) in lines.enumerated() {
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
      for call in calls {
        guard let regex = try? NSRegularExpression(pattern: call.pattern) else { continue }
        let range = NSRange(line.startIndex..., in: line)
        for match in regex.matches(in: line, range: range) {
          guard let nameRange = Range(match.range(at: 1), in: line) else { continue }
          let name = String(line[nameRange])
          if name.contains("\\(") { continue }
          if let message = problem(call.kind, name, known) {
            found.append("\(file):\(index + 1): \(message)")
          }
        }
      }
    }
    return found
  }

  private static func problem(_ kind: String, _ name: String, _ known: KnownResourceNames) -> String? {
    switch kind {
    case "r":
      return known.strings.contains(name) ? nil : "r(\"\(name)\") is not an Android string"
    case "rq":
      return known.plurals.contains(name) ? nil : "rq(\"\(name)\") is not an Android plural"
    case "ra":
      return known.arrays.contains(name) ? nil : "ra(\"\(name)\") is not an Android string array"
    case "Icon":
      return known.images.contains(name) ? nil : "Icon(\"\(name)\") is not an Android vector drawable"
    case "Image":
      return known.images.contains(name) ? nil : "Image(\"\(name)\") is not an Android vector drawable or an app image"
    default:
      return known.colors.contains(name) ? nil : "tone(\"\(name)\") is not an Android colour"
    }
  }
}

final class AndroidResourceNamesTests: XCTestCase {
  private let known = KnownResourceNames(
    strings: ["known_string"], plurals: ["known_plural"], arrays: ["known_array"],
    images: ["ic_known", "app_image"], colors: ["known_color"])

  func testScanAcceptsKnownNames() {
    let source = """
      Text(s.r("known_string", plant.name))
      Text(s.rq("known_plural", 2))
      let days = s.ra("known_array")
      Icon("ic_known", size: 20).foregroundStyle(tone("known_color"))
      Image("app_image")
      Image(systemName: "gear")
      Text(s.r(name))
      Text(s.r("known_string_\\(kind)"))
      // s.r("commented_out")
      """
    XCTAssertEqual(ResourceNameScan.problems(in: source, file: "Fixture.swift", known: known), [])
  }

  func testScanReportsEveryKindOfMistake() {
    let source = """
      Text(s.r("missing_string"))
      Text(s.rq("known_string", 1))
      Text(s.r("known_plural"))
      let a = s.ra("known_string")
      Icon("ic_missing")
      Image("not_an_image")
      Circle().fill(tone("primary_missing"))
      """
    let found = ResourceNameScan.problems(in: source, file: "Fixture.swift", known: known)
    XCTAssertEqual(found.count, 7)
    XCTAssertTrue(found[0].hasPrefix("Fixture.swift:1: r(\"missing_string\")"))
    XCTAssertTrue(found[1].hasPrefix("Fixture.swift:2: rq(\"known_string\") is not an Android plural"))
    XCTAssertTrue(found[2].hasPrefix("Fixture.swift:3:"))
    XCTAssertTrue(found[3].hasPrefix("Fixture.swift:4: ra("))
    XCTAssertTrue(found[4].hasPrefix("Fixture.swift:5: Icon("))
    XCTAssertTrue(found[5].hasPrefix("Fixture.swift:6: Image("))
    XCTAssertTrue(found[6].hasPrefix("Fixture.swift:7: tone("))
  }

  func testScreensUseOnlyNamesAndroidHas() throws {
    let s = try GeneratedResources.strings()
    var names = KnownResourceNames(
      strings: Set(s.en.strings.keys), plurals: Set(s.en.plurals.keys), arrays: Set(s.en.arrays.keys))
    names.images = try GeneratedResources.names("imageset")
    names.colors = Set(try GeneratedResources.names("colorset").map { String($0.dropFirst("color_".count)) })
    // Images the app itself owns.
    let own = GeneratedResources.ios.appendingPathComponent("App/Assets.xcassets")
    if let entries = try? FileManager.default.contentsOfDirectory(atPath: own.path) {
      for entry in entries where entry.hasSuffix(".imageset") {
        names.images.insert(String(entry.dropLast(".imageset".count)))
      }
    }
    let app = GeneratedResources.ios.appendingPathComponent("App")
    var problems = [String]()
    var scanned = 0
    for file in try FileManager.default.contentsOfDirectory(atPath: app.path).sorted()
    where file.hasSuffix(".swift") {
      let text = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
      scanned += 1
      problems += ResourceNameScan.problems(in: text, file: "ios/App/" + file, known: names)
    }
    XCTAssertGreaterThan(scanned, 10)
    XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
  }
}
