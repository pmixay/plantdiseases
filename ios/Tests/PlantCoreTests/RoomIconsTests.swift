import XCTest

@testable import PlantCore

final class RoomIconsTests: XCTestCase {
  func testPresetsMatchAndroid() throws {
    let source = try String(
      contentsOf: GeneratedResources.root.appendingPathComponent(
        "android/app/src/main/java/com/plantdiseases/app/util/RoomPresets.kt"),
      encoding: .utf8)
    let regex = try NSRegularExpression(
      pattern: "Preset\\(\"(\\w+)\", R\\.drawable\\.(\\w+), R\\.string\\.(\\w+)\\)")
    let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
    let found = matches.map { match in
      (1...3).map { String(source[Range(match.range(at: $0), in: source)!]) }
    }
    XCTAssertEqual(found, RoomIcons.presets.map { [$0.key, $0.icon, $0.label] })
    XCTAssertTrue(source.contains("?: R.drawable.\(RoomIcons.fallback)"))
  }

  func testNamesExistInAndroidResources() throws {
    let strings = try GeneratedResources.strings()
    let images = try GeneratedResources.names("imageset")
    for preset in RoomIcons.presets {
      XCTAssertTrue(strings.hasString(preset.label), preset.label)
      XCTAssertTrue(images.contains(preset.icon), preset.icon)
    }
    XCTAssertTrue(images.contains(RoomIcons.fallback))
  }

  func testIconFollowsTheLabelOnScreenOrTheKey() throws {
    let strings = try GeneratedResources.strings()
    func icon(_ name: String?, russian: Bool) -> String {
      RoomIcons.icon(forRoom: name) { strings.text($0, russian: russian) }
    }
    XCTAssertEqual(icon("Kitchen", russian: false), "ic_room_kitchen")
    XCTAssertEqual(icon(" living ROOM ", russian: false), "ic_room_living")
    XCTAssertEqual(icon("Кухня", russian: true), "ic_room_kitchen")
    XCTAssertEqual(icon("спальня", russian: true), "ic_room_bedroom")
    // The key matches in either language.
    XCTAssertEqual(icon("office", russian: true), "ic_room_office")
    XCTAssertEqual(icon("Balcony", russian: true), "ic_light")
    // A label of the other language does not, as on Android.
    XCTAssertEqual(icon("Living room", russian: true), "ic_room")
    XCTAssertEqual(icon("Гостиная", russian: false), "ic_room")
    // Any other name, a blank one and the unassigned bucket get the generic glyph.
    XCTAssertEqual(icon("Greenhouse", russian: false), "ic_room")
    XCTAssertEqual(icon("  ", russian: false), "ic_room")
    XCTAssertEqual(icon(nil, russian: false), "ic_room")
    XCTAssertEqual(icon("Bathroom", russian: false), "ic_humidity")
  }
}
