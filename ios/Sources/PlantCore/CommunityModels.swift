import Foundation

// Wire models of the community routes (`/api/community/*`), named after the server's
// JSON (`server/community_forum.py` `_post_card`, `_answers_for`, `feed`, `search`,
// `activity_for`; `community_safety.py`; `community_moderation.py` `notices_for`;
// `community_achievements.py` `progress`; `community_feeds.py` `_row_to_dict`,
// `density_grid`). Every field the server may omit or send as null is optional.

struct ForumAuthor: Codable, Equatable {
  var nickname: String?
  var author_token: String?
  var is_me: Bool?
  var is_post_author: Bool?
  /// Set when the member shows a profile photo; changes whenever the photo does.
  var avatar_version: Int?
}

struct ForumMedia: Codable, Equatable, Identifiable {
  let media_id: String
  var width: Int?
  var height: Int?
  var id: String { media_id }
}

struct ForumAIVerdict: Codable, Equatable {
  let disease: String
  var confidence: Double?
  var species: String?
}

struct ForumRecoveryUpdate: Codable, Equatable, Identifiable {
  let id: String
  var title: String?
  var created_at: Int?
}

struct ForumAnswer: Codable, Equatable, Identifiable {
  let id: String
  var parent_id: String?
  var depth: Int?
  var is_ai: Bool?
  /// Null for PlantVision's answer and for a removed answer.
  var author: ForumAuthor?
  var body: String?
  var steps: [String]?
  var diagnosis: String?
  var state: String?
  var like_count: Int?
  var not_helpful_count: Int?
  var my_reaction: String?
  var accepted: Bool?
  var verified: Bool?
  var media: [ForumMedia]?
  var created_at: Int?
  var edited_at: Int?

  var visible: Bool { (state ?? "visible") == "visible" }
  var ai: Bool { is_ai == true }
  var mine: Bool { author?.is_me == true }
}

struct ForumPost: Codable, Equatable, Identifiable {
  let id: String
  var kind: String?
  var space: String?
  var title: String?
  var body: String?
  var species: String?
  var condition: String?
  var urgent: Bool?
  var author: ForumAuthor?
  var ai: ForumAIVerdict?
  var media: [ForumMedia]?
  var media_count: Int?
  var like_count: Int?
  var answer_count: Int?
  var liked_by_me: Bool?
  var solved: Bool?
  var accepted_answer_id: String?
  var accepted_excerpt: String?
  var parent_post_id: String?
  var locked: Bool?
  var pinned: Bool?
  var state: String?
  var created_at: Int?
  var edited_at: Int?
  var last_activity_at: Int?
  var training_consent: Bool?
  var recovery_updates: [ForumRecoveryUpdate]?
  /// Only on `GET /community/posts/{id}`; a feed card has none.
  var answers: [ForumAnswer]?

  var visible: Bool { (state ?? "visible") == "visible" }
  var mine: Bool { author?.is_me == true }
  var postKind: String { kind ?? "question" }
}

/// `GET /community/feed` and `GET /community/search` (search adds `terms`).
struct ForumFeed: Codable, Equatable {
  var items: [ForumPost]
  var next_cursor: String?
  var terms: [String]?
}

struct ForumSpace: Codable, Equatable, Identifiable {
  let slug: String
  var name_en: String?
  var name_ru: String?
  var icon: String?
  var kind: String?
  var post_count: Int?
  var id: String { slug }
}

struct ForumSpaces: Codable, Equatable {
  var items: [ForumSpace]
}

/// `GET /community/spaces/following`: the slugs the member follows.
struct ForumFollowedSpaces: Codable, Equatable {
  var items: [String]
}

struct ForumSpaceFollowReply: Codable, Equatable {
  var slug: String?
  var following: Bool?
}

struct ForumMediaUpload: Codable, Equatable {
  let media_id: String
  var width: Int?
  var height: Int?
}

struct ForumLikeReply: Codable, Equatable {
  let liked: Bool
  let like_count: Int
}

struct ForumReactionReply: Codable, Equatable {
  var reaction: String?
  var like_count: Int?
  var not_helpful_count: Int?
}

struct ForumAcceptReply: Codable, Equatable {
  var accepted_answer_id: String?
}

/// `{"ok": true}` and its variants (delete, unblock, report).
struct ForumOK: Codable, Equatable {
  var ok: Bool?
  var created: Bool?
}

struct ForumBlockReply: Codable, Equatable {
  var ok: Bool?
  var created: Bool?
  var block_id: String?
  var nickname: String?
  var created_at: Int?
}

struct CommunityBlock: Codable, Equatable, Identifiable {
  let block_id: String
  var nickname: String?
  var created_at: Int?
  var id: String { block_id }
}

struct CommunityBlocks: Codable, Equatable {
  var items: [CommunityBlock]
}

struct ForumActivityItem: Codable, Equatable, Identifiable {
  /// `answer_on_post`, `reply_to_answer` or `answer_accepted`.
  let type: String
  let post_id: String
  var post_title: String?
  var post_kind: String?
  var answer_id: String?
  var nickname: String?
  var created_at: Int
  var id: String { type + post_id + (answer_id ?? "") + String(created_at) }
}

struct ForumActivity: Codable, Equatable {
  var items: [ForumActivityItem]
  var unread: Int?
}

// MARK: achievements

struct AchievementTier: Codable, Equatable {
  let tier: Int
  let threshold: Int
  var awarded_at: Int?
}

struct AchievementProgress: Codable, Equatable, Identifiable {
  let key: String
  var group: String?
  var value: Int?
  var tiers: [AchievementTier]?
  var earned_tiers: Int?
  var id: String { key }
}

struct HelperStats: Codable, Equatable {
  var accepted_answers: Int?
  var plants_saved: Int?
  var labels_taught: Int?
}

struct AchievementDiscount: Codable, Equatable {
  var achievements: Int?
  var percent: Int?
  var per_achievement: Int?
  var cap: Int?
  var unlocks_at: Int?
  var frozen: Bool?
}

struct HelperProfile: Codable, Equatable {
  var author_token: String?
  var nickname: String?
  var avatar_version: Int?
  var level: Int?
  var level_name: String?
  var leaves: Int?
  var next_level_leaves: Int?
  var stats: HelperStats?
  var earned: Int?
  var total: Int?
  var achievements: [AchievementProgress]?
  /// Only on `GET /community/me/achievements`.
  var discount: AchievementDiscount?
  var can_mark_not_helpful: Bool?
}

// MARK: moderation notices

struct ModNotice: Codable, Equatable, Identifiable {
  let action_id: String
  let action: String
  var target_type: String?
  var reason_code: String?
  var created_at: Int?
  var post_id: String?
  var post_title: String?
  var automatic: Bool?
  var appeal_state: String?
  var can_appeal: Bool?
  var id: String { action_id }
}

struct ActiveSanction: Codable, Equatable {
  let kind: String
  var until: Int?
}

struct ModNotices: Codable, Equatable {
  var active_sanction: ActiveSanction?
  var items: [ModNotice]
}

struct ModAppealReply: Codable, Equatable {
  var appeal_id: String?
  var state: String?
}

// MARK: shared scans and the map

struct CommunityScanItem: Codable, Equatable, Identifiable {
  /// The public token of the shared scan, never its publication capability.
  var scan_id: String?
  var country: String?
  var country_name_en: String?
  var country_name_ru: String?
  var region: String?
  var city: String?
  var disease: String?
  var confidence: Double?
  var species: String?
  var species_score: Double?
  /// File name under `/api/community/thumb/`.
  var thumb_path: String?
  var locale: String?
  var created_at: Int?
  var view_count: Int?
  var distance_km: Double?
  /// About 1 km rounded; only the map endpoint sends coordinates.
  var lat: Double?
  var lon: Double?
  var id: String { scan_id ?? "\(lat ?? 0),\(lon ?? 0),\(created_at ?? 0)" }
}

struct CommunityTopDisease: Codable, Equatable {
  var disease: String?
  var count: Int?
}

struct CommunityRegionSummary: Codable, Equatable {
  var country: String?
  var country_name_en: String?
  var country_name_ru: String?
  var scope: String?
  var region: String?
  var total: Int?
  var last_7d: Int?
  var top_diseases: [CommunityTopDisease]?
}

/// `GET /community/nearby`, `/map` and `/by-species`.
struct CommunityScans: Codable, Equatable {
  var items: [CommunityScanItem]
  var summary: CommunityRegionSummary?
  var scope: String?
  var country: String?
  var country_name_en: String?
  var country_name_ru: String?
  var region: String?
  var truncated: Bool?
  var location_required: Bool?
  var next_cursor: String?
  var ranking: String?
}

struct CommunityHeatCell: Codable, Equatable {
  let lat: Double
  let lon: Double
  let count: Int
}

struct CommunityHeatmap: Codable, Equatable {
  var cells: [CommunityHeatCell]
  var cell_size_deg: Double?
  var max_count: Int?
  var total: Int?
  var k: Int?
  var days: Int?
}

struct CommunityScanUploadReply: Codable, Equatable {
  var ok: Bool?
  var id: Int?
}

struct CommunityViewReply: Codable, Equatable {
  var ok: Bool?
  var counted: Bool?
  var counted_n: Int?
}
