import XCTest

@testable import PlantCore

final class ForumScreenLogicTests: XCTestCase {
  func testMonogramFollowsAndroidAvatars() {
    XCTAssertEqual(ForumMonogram.text("Томатный Король 42"), "ТК")
    XCTAssertEqual(ForumMonogram.text("Botanist of Fernwood"), "BF")
    XCTAssertEqual(ForumMonogram.text("botanist"), "BO")
    // No word of three letters starting with a letter: two letters from the hash.
    let hashed = ForumMonogram.text("42 ab")
    XCTAssertEqual(hashed.count, 2)
    XCTAssertEqual(hashed, ForumMonogram.text("42 ab"))
    XCTAssertEqual(ForumMonogram.text(nil), "AA")
  }

  func testStableHashMatchesJava() {
    // "abc".hashCode() in Java is 96354; positive values are unchanged.
    XCTAssertEqual(ForumMonogram.stableHash("abc"), 96_354)
    XCTAssertEqual(ForumMonogram.colorIndex("abc"), 96_354 % 8)
    // Long seeds overflow 32 bits and stay positive.
    let long = String(repeating: "Ficus ", count: 40)
    XCTAssertGreaterThanOrEqual(ForumMonogram.stableHash(long), 0)
    XCTAssertLessThan(ForumMonogram.colorIndex(long), ForumMonogram.palette.count)
    XCTAssertEqual(ForumMonogram.stableHash(nil), 0)
  }

  func testLastScanQuery() {
    XCTAssertNil(ForumScanQuery.latest(in: []))
    let old = Scan(date: Date(timeIntervalSince1970: 100), result: Diagnosis(class_name: "pests"))
    let newest = Scan(
      date: Date(timeIntervalSince1970: 200), result: Diagnosis(class_name: "leaf_spot"))
    XCTAssertEqual(
      ForumScanQuery.latest(in: [newest, old]),
      ForumScanQuery(condition: "leaf_spot", species: nil))
    let notPlant = Scan(
      date: Date(timeIntervalSince1970: 300), result: Diagnosis(class_name: "not_a_plant"))
    XCTAssertNil(ForumScanQuery.latest(in: [old, notPlant]))
  }

  func testDecisionPopsUpOnceAndOnlyWhenRecent() {
    let now = 1_000_000
    let fresh = ModNotice(action_id: "a", action: "warn", created_at: now - 60)
    let older = ModNotice(action_id: "b", action: "remove", created_at: now - 600)
    let first = ForumDecisionPopup.pick([older, fresh], shownAt: 0, now: now)
    XCTAssertEqual(first.show?.action_id, "a")
    XCTAssertEqual(first.shownAt, now - 60)
    let again = ForumDecisionPopup.pick([older, fresh], shownAt: first.shownAt, now: now)
    XCTAssertNil(again.show)
    let stale = ModNotice(action_id: "c", action: "ban", created_at: now - 8 * 24 * 3600)
    let late = ForumDecisionPopup.pick([stale], shownAt: 0, now: now)
    XCTAssertNil(late.show)
    XCTAssertEqual(late.shownAt, now - 8 * 24 * 3600)
  }
}
