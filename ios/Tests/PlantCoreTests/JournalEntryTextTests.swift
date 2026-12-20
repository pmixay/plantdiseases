import XCTest

@testable import PlantCore

/// Android's JournalEditorTest: an empty note keeps the sheet open, a multi-line edit is saved
/// trimmed, and a watering may be logged without a comment.
final class JournalEntryTextTests: XCTestCase {
  func testEmptyNoteIsRefusedAndMultilineTextIsTrimmed() {
    XCTAssertNil(JournalEntryText.saved("   ", needsText: PlantJournalKind.note.needsText))
    XCTAssertNil(JournalEntryText.saved(" \n\t", needsText: true))
    XCTAssertEqual(
      JournalEntryText.saved("  First\nSecond ", needsText: PlantJournalKind.note.needsText),
      "First\nSecond")
  }

  func testCareLogsMayBeSavedEmpty() {
    for kind in PlantJournalKind.allCases where kind != .note {
      XCTAssertFalse(kind.needsText, kind.rawValue)
      XCTAssertEqual(JournalEntryText.saved("", needsText: kind.needsText), "")
      XCTAssertEqual(JournalEntryText.saved(" \n ", needsText: kind.needsText), "")
    }
  }

  func testTextIsCutAtAndroidsLimit() {
    let long = String(repeating: "a", count: JournalEntryText.limit + 76)
    XCTAssertEqual(JournalEntryText.limit, 1024)
    XCTAssertEqual(JournalEntryText.clipped(long).count, 1024)
    XCTAssertEqual(JournalEntryText.saved(long, needsText: true)?.count, 1024)
    XCTAssertEqual(JournalEntryText.clipped("short"), "short")
  }
}
