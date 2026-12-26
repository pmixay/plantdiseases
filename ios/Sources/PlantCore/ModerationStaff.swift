import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// The staff side of community moderation, as Android's `ModerationActivity` and
// `ModerationController` use it (`/api/community/admin/*`, `server/routes_moderation.py`).
// The server checks every role again; this only decides what the screen offers.

/// One role of a staff member (`StaffRole`).
struct ModerationRole: Codable, Equatable {
  let role: String
  var scope: String?
}

/// `GET /community/admin/me` (`StaffMe`).
struct ModerationStaff: Codable, Equatable {
  var available: Bool?
  var roles: [ModerationRole]?

  private func has(_ role: String) -> Bool { (roles ?? []).contains { $0.role == role } }

  var isAdmin: Bool { has("admin") }
  var isModerator: Bool { isAdmin || has("moderator") }
  var isExpert: Bool { isAdmin || has("expert") }
  var isStaff: Bool { !(roles ?? []).isEmpty }

  /// The queue chips the member sees, in Android's order: moderators get reports, hidden,
  /// appeals and rewards, experts the label review.
  var queues: [ModerationKind] {
    guard isStaff else { return [] }
    var kinds = [ModerationKind]()
    if isModerator { kinds += [.reports, .hidden, .appeals, .rewards] }
    if isExpert { kinds.append(.labels) }
    return kinds
  }

  /// The chip checked when the screen opens.
  var firstQueue: ModerationKind? { queues.first }
}

/// The queues of the staff screen (`kind` of `GET /community/admin/queue`).
enum ModerationKind: String, CaseIterable, Identifiable {
  case reports, hidden, appeals, rewards
  case labels = "label_review"
  var id: String { rawValue }
}

/// The colour of a queue row's side bar.
enum ModerationSeverity: Equatable {
  case red, amber, blue
}

/// One row of a moderation queue (`ModQueueItem`). Which fields are set depends on the queue.
struct ModerationQueueItem: Codable, Equatable {
  var target_type: String?
  var target_id: String?
  var post_id: String?
  var report_count: Int?
  var reasons: [String]?
  var excerpt: String?
  var state: String?
  var space: String?
  var author: ForumAuthor?
  var appeal_id: String?
  var text: String?
  var action: String?
  var reason_code: String?
  var title: String?
  var ai_disease: String?
  var ai_confidence: Double?
  var community_label: String?
  var ai_not_helpful: Int?
  var nickname: String?
  var author_token: String?
  var reason: String?
  var created_at: Int?

  /// Reports past this count hid the content automatically: the row turns red.
  static let autoHide = 3

  func severity(in kind: ModerationKind) -> ModerationSeverity {
    switch kind {
    case .reports: return (report_count ?? 0) >= Self.autoHide ? .red : .amber
    case .hidden, .rewards: return .amber
    case .appeals, .labels: return .blue
    }
  }

  /// Author, space and a non-visible state, the parts of the meta line Android shows.
  /// The state comes back as its raw value; the screen words it.
  var metaParts: (nickname: String?, space: String?, state: String?) {
    let nick = author?.nickname?.trimmingCharacters(in: .whitespaces)
    return (
      nick?.isEmpty == false ? nick : nil,
      space?.isEmpty == false ? space : nil,
      (state != nil && state != "visible") ? state : nil
    )
  }

  /// AI confidence as Android prints it: truncated to a whole percent.
  var aiPercent: Int { Int(((ai_confidence ?? 0) * 100).rounded(.towardZero)) }
}

struct ModerationQueuePage: Codable, Equatable {
  var kind: String?
  var items: [ModerationQueueItem]
}

/// Moderator reason codes, in Android's order (`ForumUi.MOD_REASONS`).
enum ModerationReasons {
  static let codes = [
    "spam", "harassment", "dangerous_advice", "off_topic", "inappropriate_image", "privacy",
    "duplicate", "other_rules",
  ]
  /// Member report reasons (`ForumUi.REPORT_REASONS`), which a report row also names.
  static let reportCodes = ReportReason.allCases.map(\.rawValue)
}

/// Request builders of the staff routes, as `ForumRepository` sends them.
enum ModerationAPI {
  private static let base = "community/admin/"

  static func me() -> URLRequest { API.request(base + "me") }

  static func queue(_ kind: ModerationKind) -> URLRequest {
    API.request(base + "queue", query: ["kind": kind.rawValue])
  }

  /// "Keep" on a report and "Restore" on hidden content: the reports are dismissed.
  static func dismissReports(type: String, id: String) throws -> URLRequest {
    try API.json(base + "reports/dismiss", ["target_type": type, "target_id": id])
  }

  /// A post or answer action ("remove" with a reason, "restore", "lock"...).
  static func act(type: String, id: String, action: String, reason: String?) throws -> URLRequest {
    var body: [String: Any] = ["action": action]
    if let reason { body["reason_code"] = reason }
    let path = type == "answer" ? "answers/" : "posts/"
    return try API.json(base + path + id + "/action", body)
  }

  static func resolveAppeal(_ id: String, overturn: Bool) throws -> URLRequest {
    try API.json(base + "appeals/" + id + "/resolve", ["decision": overturn ? "overturn" : "uphold"])
  }

  static func rewardFreeze(_ authorToken: String, frozen: Bool) throws -> URLRequest {
    try API.json(base + "actors/" + authorToken + "/rewards", ["frozen": frozen])
  }
}
