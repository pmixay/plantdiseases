import Foundation

// The account service's answers (`account-server/app/api/schemas.py`). Field names are the
// server's snake_case names. Fields the server always sends are still optional where a
// newer server could drop them without breaking the app.

/// The public identity a session carries: the community nickname and actor.
struct AccountProfile: Codable, Equatable {
  var nickname: String
  let community_actor_id: String
}

/// One signed-in device of the member (`SessionView`).
struct AccountDevice: Decodable, Equatable, Identifiable {
  let session_id: String
  let installation_id: String?
  let device_label: String?
  let created_at: String?
  let last_used_at: String?
  let idle_expires_at: String?
  let absolute_expires_at: String?
  let current: Bool
  var id: String { session_id }
  var lastUsed: Date? { last_used_at.flatMap(AccountDate.parse) }
}

/// The answer of every sign-in step: a session (`authenticated`, or the provisional one of
/// `confirmation_required`), or a pending signup (`profile_required`,
/// `verification_required`).
struct AuthAnswer: Decodable {
  let status: String
  let access_token: String?
  let refresh_token: String?
  let token_type: String?
  let expires_in: Int?
  let profile: AccountProfile?
  let session: AccountDevice?
  let provider: String?
  let pending_signup_token: String?

  /// What the answer means for the client, or nil when it is not a shape the app knows.
  var outcome: AuthOutcome? {
    switch status {
    case "authenticated", "confirmation_required":
      guard let access_token, let refresh_token, let profile, let session else { return nil }
      return .session(
        AuthSession(
          accessToken: access_token, refreshToken: refresh_token,
          expiresIn: expires_in ?? 900, profile: profile, sessionID: session.session_id))
    case "profile_required", "verification_required":
      guard let pending_signup_token, !pending_signup_token.isEmpty else { return nil }
      let pending = PendingToken(
        provider: provider ?? "email", token: pending_signup_token, expiresIn: expires_in ?? 600)
      return status == "profile_required" ? .profileRequired(pending) : .verificationRequired(pending)
    default:
      return nil
    }
  }
}

struct AuthSession: Equatable {
  let accessToken: String
  let refreshToken: String
  let expiresIn: Int
  let profile: AccountProfile
  let sessionID: String
}

struct PendingToken: Codable, Equatable {
  let provider: String
  let token: String
  let expiresIn: Int
}

enum AuthOutcome: Equatable {
  case session(AuthSession)
  case profileRequired(PendingToken)
  case verificationRequired(PendingToken)
}

struct PasswordResetAnswer: Decodable {
  let status: String
  let expires_in: Int?
  /// The mailed code works only with this token (the request asks for it with `with_token`).
  let reset_token: String?
}

struct DeviceList: Decodable {
  let sessions: [AccountDevice]
}

struct ReauthAnswer: Decodable {
  let reauth_token: String
  let scope: String?
  let expires_in: Int?
}

/// `GET /v1/me`.
struct AccountMe: Decodable, Equatable {
  struct Provider: Decodable, Equatable {
    let provider: String
    let display_name: String?
    let avatar_url: String?
    let refreshed_at: String?
  }
  let nickname: String
  let community_actor_id: String
  let primary_provider: Provider?
  let linked_providers: [Provider]?
  let nickname_changed_at: String?
  let created_at: String?
  let updated_at: String?
  let state: String?

  /// The sign-in methods of the account, primary first, without repeats.
  var providers: [String] {
    var seen = [String]()
    for name in [primary_provider?.provider].compactMap({ $0 })
      + (linked_providers ?? []).map(\.provider) where !seen.contains(name)
    {
      seen.append(name)
    }
    return seen
  }

  /// When the nickname may change again (every 30 days), nil when it may change now.
  func nicknameLockedUntil(now: Date) -> Date? {
    guard let changed = nickname_changed_at.flatMap(AccountDate.parse) else { return nil }
    let next = changed.addingTimeInterval(AccountPolicy.nicknameInterval)
    return next > now ? next : nil
  }
}

struct NicknameAnswer: Decodable {
  let nickname: String
  let access_token: String
  let token_type: String?
  let expires_in: Int?
}

struct DeletionAnswer: Decodable {
  let status: String
}

/// `GET /v1/entitlements`: the plan and today's quotas.
struct Entitlements: Decodable, Equatable {
  struct Quota: Decodable, Equatable, Identifiable {
    let feature: String
    let daily_limit: Int
    let remaining: Int
    let reset_at: String?
    var id: String { feature }
  }
  let plan: String
  let status: String?
  let valid_until: String?
  let auto_renewing: Bool?
  let billing_available: Bool?
  let quota_policy_version: String?
  let quotas: [Quota]?

  /// The plan as a rank; an unknown plan name counts as free.
  var tier: PlanTier { PlanTier(rawValue: plan) ?? .free }

  /// Quotas in the account service's feature order, unknown features last.
  var orderedQuotas: [Quota] {
    (quotas ?? []).sorted {
      (PlanCatalog.featureOrder.firstIndex(of: $0.feature) ?? 99)
        < (PlanCatalog.featureOrder.firstIndex(of: $1.feature) ?? 99)
    }
  }
}

/// The plans in rising order, as the account service names them.
enum PlanTier: String, CaseIterable, Comparable, Codable {
  case free, plus, pro
  static func < (a: PlanTier, b: PlanTier) -> Bool {
    allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
  }
}

/// `GET /api/community/me/achievements`, only what the profile needs: the member's public
/// author token and the version of the profile photo.
struct CommunitySelf: Decodable {
  let author_token: String?
  let avatar_version: Int64?
  let nickname: String?
}

/// `PUT /api/community/me/avatar`.
struct AvatarUpload: Decodable {
  let author_token: String?
  let avatar_version: Int64?
  let size: Int?
}

/// The account service's timestamps: ISO 8601 in UTC, with or without fractions.
enum AccountDate {
  static func parse(_ text: String) -> Date? {
    let plain = ISO8601DateFormatter()
    if let date = plain.date(from: text) { return date }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text)
  }
}
