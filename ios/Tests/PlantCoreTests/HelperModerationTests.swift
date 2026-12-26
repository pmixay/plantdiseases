import Foundation
import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The helper profile numbers, the staff queues and community membership rules, checked
/// against what Android's `HelperProfileActivity`, `ModerationActivity`, `SimilarScans` and
/// `CommunityUploader` do.
final class HelperModerationTests: XCTestCase {
  private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
  }

  private func achievement(value: Int, tiers: [(Int, Int?)], earned: Int) -> AchievementProgress {
    AchievementProgress(
      key: "pest_control", group: nil, value: value,
      tiers: tiers.enumerated().map {
        AchievementTier(tier: $0.offset + 1, threshold: $0.element.0, awarded_at: $0.element.1)
      },
      earned_tiers: earned)
  }

  func testLevelBar() {
    XCTAssertEqual(HelperProgress.levelPercent(leaves: 75, next: 300), 25)
    XCTAssertEqual(HelperProgress.levelPercent(leaves: 400, next: 300), 100)
    XCTAssertEqual(HelperProgress.levelPercent(leaves: 10, next: nil), 100)
    XCTAssertEqual(HelperProgress.levelPercent(leaves: 5, next: 0), 100)
  }

  func testAchievementStates() {
    let locked = achievement(value: 1, tiers: [(3, nil), (10, nil)], earned: 0)
    XCTAssertEqual(HelperProgress.badge(locked), .locked)
    XCTAssertEqual(HelperProgress.percent(locked), 33)
    XCTAssertEqual(HelperProgress.counts(locked)?.value, 1)
    XCTAssertEqual(HelperProgress.counts(locked)?.threshold, 3)
    XCTAssertTrue(HelperProgress.showsTierPill(locked))

    let earned = achievement(value: 12, tiers: [(3, 1), (10, nil), (25, nil)], earned: 1)
    XCTAssertEqual(HelperProgress.badge(earned), .earned)
    XCTAssertEqual(HelperProgress.counts(earned)?.value, 10)
    XCTAssertEqual(HelperProgress.percent(earned), 100)

    let done = achievement(value: 1, tiers: [(1, 1)], earned: 1)
    XCTAssertEqual(HelperProgress.badge(done), .complete)
    XCTAssertNil(HelperProgress.counts(done))
    XCTAssertEqual(HelperProgress.percent(done), 100)
    XCTAssertFalse(HelperProgress.showsTierPill(done))
  }

  func testDiscountLine() {
    var discount = AchievementDiscount(
      achievements: 2, percent: 4, per_achievement: 2, cap: 40, unlocks_at: nil, frozen: false)
    XCTAssertEqual(
      HelperProgress.discountLine(discount),
      .detail(achievements: 2, perAchievement: 2, more: 18, cap: 40))
    discount.unlocks_at = 1_800_000_000
    XCTAssertEqual(HelperProgress.discountLine(discount), .waiting(unlocksAt: 1_800_000_000))
    discount.frozen = true
    XCTAssertEqual(HelperProgress.discountLine(discount), .frozen)
    XCTAssertEqual(
      HelperProgress.discountLine(AchievementDiscount(percent: 40, cap: 40)), .maximum(cap: 40))
  }

  func testStaffRoles() throws {
    let moderator = try decode(
      ModerationStaff.self, #"{"available": true, "roles": [{"role": "moderator", "scope": "*"}]}"#)
    XCTAssertTrue(moderator.isModerator)
    XCTAssertFalse(moderator.isExpert)
    XCTAssertEqual(moderator.queues, [.reports, .hidden, .appeals, .rewards])
    XCTAssertEqual(moderator.firstQueue, .reports)

    let expert = try decode(ModerationStaff.self, #"{"roles": [{"role": "expert"}]}"#)
    XCTAssertEqual(expert.queues, [.labels])
    XCTAssertEqual(expert.firstQueue, .labels)

    let admin = try decode(ModerationStaff.self, #"{"roles": [{"role": "admin"}]}"#)
    XCTAssertEqual(admin.queues, [.reports, .hidden, .appeals, .rewards, .labels])

    let member = try decode(ModerationStaff.self, #"{"available": true, "roles": []}"#)
    XCTAssertFalse(member.isStaff)
    XCTAssertNil(member.firstQueue)
  }

  func testQueueRows() throws {
    let page = try decode(
      ModerationQueuePage.self,
      """
      {"kind": "reports", "items": [
        {"target_type": "answer", "target_id": "fa1", "post_id": "fp1", "report_count": 3,
         "reasons": ["spam_or_misleading"], "excerpt": "Buy now", "state": "hidden",
         "space": "pests", "author": {"nickname": "ann", "author_token": "ca1"}},
        {"target_type": "post", "target_id": "fp2", "report_count": 1, "state": "visible"}]}
      """)
    XCTAssertEqual(page.items[0].severity(in: .reports), .red)
    XCTAssertEqual(page.items[1].severity(in: .reports), .amber)
    XCTAssertEqual(page.items[0].severity(in: .appeals), .blue)
    XCTAssertEqual(page.items[0].metaParts.nickname, "ann")
    XCTAssertEqual(page.items[0].metaParts.state, "hidden")
    XCTAssertNil(page.items[1].metaParts.state)
    XCTAssertEqual(ModerationQueueItem(ai_confidence: 0.879).aiPercent, 87)
  }

  func testStaffRequests() throws {
    XCTAssertEqual(
      ModerationAPI.queue(.labels).url?.absoluteString,
      API.root.absoluteString + "community/admin/queue?kind=label_review")
    let remove = try ModerationAPI.act(type: "answer", id: "fa1", action: "remove", reason: "spam")
    XCTAssertEqual(remove.url?.path, "/api/community/admin/answers/fa1/action")
    let body = try XCTUnwrap(
      JSONSerialization.jsonObject(with: XCTUnwrap(remove.httpBody)) as? [String: String])
    XCTAssertEqual(body, ["action": "remove", "reason_code": "spam"])
    let restore = try ModerationAPI.act(type: "post", id: "fp1", action: "restore", reason: nil)
    XCTAssertEqual(restore.url?.path, "/api/community/admin/posts/fp1/action")
    let appeal = try ModerationAPI.resolveAppeal("ap1", overturn: false)
    XCTAssertEqual(
      try JSONSerialization.jsonObject(with: XCTUnwrap(appeal.httpBody)) as? [String: String],
      ["decision": "uphold"])
    XCTAssertEqual(ModerationReasons.codes.count, 8)
  }

  func testShareAttemptsAreOncePerScan() throws {
    var attempts = ShareAttempts()
    XCTAssertFalse(attempts.tried("t1"))
    attempts.record("t1")
    attempts.record("t1")
    XCTAssertEqual(attempts.tokens, ["t1"])
    for index in 0..<(ShareAttempts.limit + 5) { attempts.record("x\(index)") }
    XCTAssertEqual(attempts.tokens.count, ShareAttempts.limit)
    XCTAssertFalse(attempts.tried("t1"))
    let copy = try JSONDecoder().decode(
      ShareAttempts.self, from: JSONEncoder().encode(attempts))
    XCTAssertEqual(copy, attempts)

    let now = Date()
    XCTAssertTrue(ShareAttempts.fresh(now.addingTimeInterval(-60), now: now))
    XCTAssertFalse(ShareAttempts.fresh(now.addingTimeInterval(-3600), now: now))
  }

  func testSimilarScans() {
    let items = [
      CommunityScanItem(scan_id: "a", disease: "leaf_spot", species: "Ficus elastica"),
      CommunityScanItem(scan_id: "b", disease: "leaf_spot", species: nil),
      CommunityScanItem(scan_id: "c", disease: "leaf_spot", species: "Monstera deliciosa"),
      CommunityScanItem(scan_id: "d", disease: "pests", species: "Ficus elastica"),
    ]
    XCTAssertEqual(
      ShareSimilar.filter(items, disease: "leaf_spot", species: " ficus ELASTICA").map(\.id),
      ["a", "b"])
    XCTAssertEqual(ShareSimilar.filter(items, disease: "leaf_spot", species: nil).count, 3)
    XCTAssertEqual(ShareSimilar.lockedItems(similar: [], recent: items).count, 4)
    XCTAssertEqual(ShareSimilar.kilometres(0.2), 1)
    XCTAssertEqual(ShareSimilar.kilometres(3.6), 4)
    XCTAssertNil(ShareSimilar.kilometres(nil))

    let location = CoarseLocation(lat: 52.2297, lon: 21.0122, country: "PL", city: "Warsaw")
    let query = URLComponents(
      url: ShareSimilar.request(disease: "leaf_spot", species: "Ficus", location: location).url!,
      resolvingAgainstBaseURL: false)?.queryItems ?? []
    let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(values["lat"], "52.23")
    XCTAssertEqual(values["disease"], "leaf_spot")
    XCTAssertEqual(values["species"], "Ficus")
    XCTAssertEqual(values["limit"], "12")
    XCTAssertNil(values["scope"])
  }

  func testShareCarriesTheSpecies() throws {
    let share = ScanShare(token: "0123456789abcdef", disease: "leaf_spot", confidence: 0.9)
    let request = CommunityAPI.shareScan(
      share, jpeg: Data(), location: nil, locale: "en", species: "Ficus elastica", speciesScore: 0.8)
    let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
    XCTAssertTrue(body.contains("name=\"species\"\r\n\r\nFicus elastica"))
    XCTAssertTrue(body.contains("name=\"species_score\"\r\n\r\n0.8000"))
  }
}
