import XCTest

@testable import PlantCore

/// Every community DTO decodes a sample shaped like the server's own output
/// (`community_forum._post_card`, `_answers_for`, `feed`, `search`, `activity_for`,
/// `community_safety`, `community_moderation.notices_for`, `community_achievements.progress`,
/// `community_feeds._row_to_dict`, `density_grid`, `routes_community`).
final class CommunityDecodingTests: XCTestCase {
  func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
  }

  static let card = """
    {"id": "fp0123456789abcdef0123456789abcd", "kind": "scan", "space": "pests",
     "title": "", "body": "White fluff under the leaves", "species": "Monstera deliciosa",
     "condition": null, "urgent": false,
     "author": {"nickname": "fern_fan", "author_token": "ca0123456789abcdef0123456789abcd",
                "is_me": false, "avatar_version": 1733990400},
     "ai": {"disease": "pests", "confidence": 0.82, "species": null},
     "media": [{"media_id": "fm0123456789abcdef0123456789abcd", "width": 1200, "height": 900}],
     "media_count": 2, "like_count": 3, "answer_count": 1, "liked_by_me": true,
     "solved": true, "accepted_answer_id": "fa0123456789abcdef0123456789abcd",
     "accepted_excerpt": "Wipe with alcohol", "parent_post_id": null, "locked": false,
     "pinned": false, "state": "visible", "created_at": 1733990400, "edited_at": null,
     "last_activity_at": 1733994000}
    """

  func testFeedPage() throws {
    let feed = try decode(
      ForumFeed.self, "{\"items\": [\(Self.card)], \"next_cursor\": \"MjA\"}")
    XCTAssertEqual(feed.next_cursor, "MjA")
    let post = try XCTUnwrap(feed.items.first)
    XCTAssertEqual(post.ai?.disease, "pests")
    XCTAssertEqual(post.media?.first?.width, 1200)
    XCTAssertEqual(post.author?.avatar_version, 1_733_990_400)
    XCTAssertTrue(post.visible)
    XCTAssertFalse(post.mine)
    XCTAssertNil(post.answers)
    XCTAssertEqual(ForumLabels.titleSource(post), .scanFallback("pests"))
    XCTAssertEqual(ForumLabels.verdict(post.ai)?.disease, "pests")
    XCTAssertEqual(ForumLabels.verdict(post.ai)?.percent, 82)
    let search = try decode(
      ForumFeed.self, "{\"items\": [], \"terms\": [\"mealy\"], \"next_cursor\": null}")
    XCTAssertEqual(search.terms, ["mealy"])
  }

  func testThread() throws {
    let detail = """
      {"id": "fp0123456789abcdef0123456789abcd", "kind": "question", "space": "general",
       "title": "Yellow leaves", "body": "Full body", "species": null, "condition": "leaf_spot",
       "urgent": true, "author": {"nickname": "me", "author_token": "ca1", "is_me": true,
       "avatar_version": null}, "ai": null, "media": [], "media_count": 0, "like_count": 0,
       "answer_count": 2, "liked_by_me": false, "solved": false, "accepted_answer_id": null,
       "accepted_excerpt": null, "parent_post_id": null, "locked": false, "pinned": false,
       "state": "visible", "created_at": 1, "edited_at": 2, "last_activity_at": 3,
       "training_consent": false,
       "recovery_updates": [{"id": "fp2", "title": "Better now", "created_at": 9}],
       "answers": [
        {"id": "fa1", "parent_id": null, "depth": 0, "is_ai": true, "author": null, "body": "",
         "steps": [], "diagnosis": "leaf_spot", "state": "visible", "like_count": 0,
         "not_helpful_count": 1, "my_reaction": null, "accepted": false, "verified": false,
         "media": [], "created_at": 1, "edited_at": null},
        {"id": "fa2", "parent_id": "fa1", "depth": 1, "is_ai": false,
         "author": {"nickname": "helper", "author_token": "ca2", "is_me": false,
                    "is_post_author": false, "avatar_version": 5},
         "body": "Cut the spotted leaves", "steps": ["Cut", "Dry"], "diagnosis": null,
         "state": "visible", "like_count": 4, "not_helpful_count": 0, "my_reaction": "like",
         "accepted": false, "verified": true,
         "media": [{"media_id": "fm1", "width": 10, "height": 10}],
         "created_at": 5, "edited_at": null}]}
      """
    let post = try decode(ForumPost.self, detail)
    XCTAssertTrue(post.mine)
    XCTAssertEqual(post.recovery_updates?.first?.title, "Better now")
    XCTAssertEqual(post.answers?.count, 2)
    XCTAssertTrue(post.answers?[0].ai == true)
    XCTAssertNil(post.answers?[0].author)
    XCTAssertEqual(post.answers?[1].steps, ["Cut", "Dry"])
    XCTAssertEqual(post.answers?[1].reactionState, ReactionState(mine: "like", likes: 4, notHelpful: 0))
    XCTAssertEqual(ForumLabels.threadStatus(post), .urgent)
    XCTAssertEqual(ForumLabels.feedStatus(post), .urgent)
  }

  func testSmallReplies() throws {
    XCTAssertEqual(
      try decode(
        ForumSpaces.self,
        """
        {"items": [{"slug": "pests", "name_en": "Pests", "name_ru": "Вредители", "icon": "bug",
                    "kind": "problem", "post_count": 12}]}
        """
      ).items.first?.post_count, 12)
    XCTAssertEqual(
      try decode(ForumFollowedSpaces.self, "{\"items\": [\"pests\", \"ferns\"]}").items.count, 2)
    XCTAssertEqual(
      try decode(ForumSpaceFollowReply.self, "{\"slug\": \"pests\", \"following\": true}")
        .following, true)
    XCTAssertEqual(
      try decode(ForumMediaUpload.self, "{\"media_id\": \"fm1\", \"width\": 1600, \"height\": 1200}")
        .media_id, "fm1")
    XCTAssertEqual(
      try decode(ForumLikeReply.self, "{\"liked\": false, \"like_count\": 2}"),
      ForumLikeReply(liked: false, like_count: 2))
    XCTAssertEqual(
      try decode(
        ForumReactionReply.self, "{\"reaction\": null, \"like_count\": 1, \"not_helpful_count\": 0}"
      ).like_count, 1)
    XCTAssertEqual(
      try decode(ForumAcceptReply.self, "{\"accepted_answer_id\": null}").accepted_answer_id, nil)
    XCTAssertEqual(try decode(ForumOK.self, "{\"ok\": true, \"created\": false}").created, false)
    XCTAssertEqual(
      try decode(
        ForumBlockReply.self,
        "{\"ok\": true, \"created\": true, \"block_id\": \"cb0123\", \"nickname\": \"x\", \"created_at\": 5}"
      ).block_id, "cb0123")
    XCTAssertEqual(
      try decode(
        CommunityBlocks.self,
        "{\"items\": [{\"block_id\": \"cb1\", \"nickname\": null, \"created_at\": 7}]}"
      ).items.first?.nickname, nil)
    XCTAssertEqual(
      try decode(ModAppealReply.self, "{\"appeal_id\": \"ap1\", \"state\": \"pending\"}").state,
      "pending")
    XCTAssertEqual(try decode(CommunityScanUploadReply.self, "{\"ok\": true, \"id\": 42}").id, 42)
    XCTAssertEqual(
      try decode(CommunityViewReply.self, "{\"ok\": true, \"counted\": true, \"counted_n\": 1}")
        .counted_n, 1)
  }

  func testActivity() throws {
    let activity = try decode(
      ForumActivity.self,
      """
      {"items": [
        {"type": "answer_on_post", "post_id": "fp1", "post_title": "Help", "post_kind": "question",
         "answer_id": "fa1", "nickname": "ann", "created_at": 20},
        {"type": "answer_accepted", "post_id": "fp2", "post_title": "Ficus", "post_kind": null,
         "answer_id": "fa2", "nickname": "", "created_at": 10}],
       "unread": 2}
      """)
    XCTAssertEqual(activity.unread, 2)
    XCTAssertEqual(activity.items[0].nickname, "ann")
    XCTAssertEqual(activity.items[1].type, "answer_accepted")
  }

  func testAchievements() throws {
    let profile = try decode(
      HelperProfile.self,
      """
      {"author_token": "ca1", "nickname": "fern_fan", "avatar_version": null, "level": 2,
       "level_name": "sprout", "leaves": 75, "next_level_leaves": 300,
       "stats": {"accepted_answers": 3, "plants_saved": 1, "labels_taught": 0},
       "earned": 2, "total": 30,
       "achievements": [{"key": "first_aid", "group": "helping", "value": 1,
         "tiers": [{"tier": 1, "threshold": 1, "awarded_at": 1733990400}], "earned_tiers": 1}],
       "discount": {"achievements": 2, "percent": 4, "per_achievement": 2, "cap": 40,
                    "unlocks_at": null, "frozen": false},
       "can_mark_not_helpful": true}
      """)
    XCTAssertEqual(profile.stats?.accepted_answers, 3)
    XCTAssertEqual(profile.achievements?.first?.tiers?.first?.awarded_at, 1_733_990_400)
    XCTAssertEqual(profile.discount?.percent, 4)
    XCTAssertEqual(HelperProgress.levelPercent(leaves: profile.leaves ?? 0, next: profile.next_level_leaves), 25)
    XCTAssertEqual(HelperProgress.badge(try XCTUnwrap(profile.achievements?.first)), .complete)
  }

  func testNotices() throws {
    let notices = try decode(
      ModNotices.self,
      """
      {"active_sanction": {"kind": "mute", "until": 1734000000},
       "items": [{"action_id": "ma0123456789abcdef0123456789abcd", "action": "remove",
         "target_type": "answer", "reason_code": "spam", "created_at": 5, "post_id": "fp1",
         "post_title": "Help", "automatic": false, "appeal_state": null, "can_appeal": true}]}
      """)
    XCTAssertEqual(notices.active_sanction?.kind, "mute")
    let notice = try XCTUnwrap(notices.items.first)
    XCTAssertEqual(notice.reason_code, "spam")
    XCTAssertNil(notice.appeal_state)
    XCTAssertEqual(
      try decode(ModNotices.self, "{\"active_sanction\": null, \"items\": []}").items, [])
  }

  func testSharedScans() throws {
    let nearby = try decode(
      CommunityScans.self,
      """
      {"items": [{"scan_id": "pub123", "country": "PL", "region": "Warsaw", "city": "Warsaw",
         "disease": "leaf_spot", "confidence": 0.7, "species": null, "species_score": null,
         "thumb_path": "abc.jpg", "locale": "en", "created_at": 1, "view_count": 3,
         "distance_km": 4.2, "country_name_en": "Poland", "country_name_ru": "Польша"}],
       "summary": {"country": "PL", "country_name_en": "Poland", "country_name_ru": "Польша",
         "scope": "nearby", "region": "Warsaw", "total": 10, "last_7d": 2,
         "top_diseases": [{"disease": "pests", "count": 4}], "top_regions": []},
       "ranking": "recent", "next_cursor": null, "country": "PL", "country_name_en": "Poland",
       "country_name_ru": "Польша", "scope": "nearby", "region": "Warsaw",
       "location_required": false}
      """)
    XCTAssertEqual(nearby.items.first?.view_count, 3)
    XCTAssertEqual(ForumLabels.place(nearby.items[0], ru: true), "Warsaw, Польша")
    XCTAssertEqual(nearby.summary?.top_diseases?.first?.count, 4)
    let worldwide = try decode(
      CommunityScans.self,
      """
      {"items": [], "summary": {"country": null, "country_name_en": "Worldwide",
       "country_name_ru": "по всему миру", "scope": "worldwide", "region": null, "total": 0,
       "last_7d": 0, "top_diseases": [], "top_regions": []}, "ranking": "recent",
       "next_cursor": null, "country": null, "scope": "worldwide", "region": null,
       "location_required": false}
      """)
    XCTAssertEqual(worldwide.scope, "worldwide")
    let map = try decode(
      CommunityScans.self,
      """
      {"items": [{"scan_id": "pub1", "country": "", "region": "", "city": "", "lat": 52.23,
        "lon": 21.01, "disease": "pests", "confidence": null, "species": null,
        "species_score": null, "thumb_path": null, "locale": null, "created_at": 4,
        "country_name_en": null, "country_name_ru": null}], "truncated": true}
      """)
    XCTAssertEqual(map.truncated, true)
    XCTAssertEqual(map.items.first?.lat, 52.23)
    let heat = try decode(
      CommunityHeatmap.self,
      """
      {"cells": [{"lat": 52.0, "lon": 21.0, "count": 5}], "cell_size_deg": 0.5,
       "max_count": 5, "total": 5, "k": 3, "days": 30}
      """)
    XCTAssertEqual(MapClusters.heat(heat.cells[0], max: heat.max_count), 1)
  }
}
