import Foundation

/// Where the account of this install stands (Android `auth/AuthState.kt`).
enum AccountPhase: Equatable {
  /// A stored credential is being checked; sign-in waits.
  case restoring
  case guest
  /// An email registration waits for the six-digit code (kept in memory only).
  case verification(VerificationStep)
  /// A provider or email identity is verified and the account needs its public nickname.
  /// `nickname` is set once a completion request may have reached the server: from then on
  /// it is frozen, and retries send exactly the same value.
  case profileRequired(nickname: String?)
  case member(AccountProfile)
  /// The credential is kept but cannot be checked now (offline, server error, rate limit).
  /// Member-only actions wait until a refresh succeeds.
  case unavailable

  var member: AccountProfile? {
    if case .member(let profile) = self { return profile }
    return nil
  }
}

/// The code step of an email registration.
struct VerificationStep: Equatable {
  let email: String
  let pendingToken: String
  let expiresIn: Int
  let installationID: String
  var minutes: Int { max(1, (expiresIn + 59) / 60) }
}

/// What happened to the session; `AccountReducer` turns it into the next phase.
enum AccountEvent: Equatable {
  case restoring
  case noCredential
  case signedIn(AccountProfile)
  case nicknameChanged(String)
  case verificationSent(VerificationStep)
  case pendingSignup(nickname: String?)
  case refreshFailed(AccountError)
  case signedOut
  case unavailable
}

enum AccountReducer {
  static func reduce(_ phase: AccountPhase, _ event: AccountEvent) -> AccountPhase {
    switch event {
    case .restoring: return .restoring
    case .noCredential, .signedOut: return .guest
    case .signedIn(let profile): return .member(profile)
    case .nicknameChanged(let nickname):
      guard case .member(var profile) = phase else { return phase }
      profile.nickname = nickname
      return .member(profile)
    case .verificationSent(let step): return .verification(step)
    case .pendingSignup(let nickname): return .profileRequired(nickname: nickname)
    // A definitive refusal ends the session; anything else keeps the credential for later.
    case .refreshFailed(let error): return error.endsSession ? .guest : .unavailable
    case .unavailable: return .unavailable
    }
  }
}

/// What to do after a failed signup completion (Android `AuthRepository.completeProfile`).
enum SignupDecision: Equatable {
  /// Refused before anything was created: the nickname may be edited and sent again with
  /// the same completion id.
  case reopenNickname
  /// The pending token or the completion window expired: the account may or may not have
  /// been confirmed. A refresh with the stored credential tells which.
  case reconcile
  /// The server proved the signup was abandoned: forget it on this phone.
  case abandon
  /// Anything else, network trouble above all: keep the operation and retry it exactly.
  case keep

  static let ambiguous: Set<String> = ["pending_signup_expired", "signup_completion_expired"]
  static let abandoned: Set<String> = [
    "pending_signup_replayed", "signup_completion_cancelled", "signup_completion_conflict",
  ]

  static func of(_ error: AccountError, confirmationAttempted: Bool) -> SignupDecision {
    let code = error.code ?? ""
    if code == "nickname_invalid" || code == "nickname_taken" {
      return confirmationAttempted ? .keep : .reopenNickname
    }
    if ambiguous.contains(code) { return .reconcile }
    if abandoned.contains(code) { return .abandon }
    return .keep
  }
}

/// The access token in memory, with the clock maths of its renewal.
struct AccessToken: Equatable {
  let value: String
  let issuedAt: Date
  let expiresAt: Date
  /// Renew this long before the token expires, so a request never leaves with a token that
  /// dies on the way.
  static let margin: TimeInterval = 60

  init(_ value: String, expiresIn: Int, now: Date) {
    self.value = value
    issuedAt = now
    expiresAt = now.addingTimeInterval(TimeInterval(max(0, expiresIn)))
  }

  func usable(at now: Date) -> Bool { now < expiresAt.addingTimeInterval(-Self.margin) }
  /// Issued so recently that a caller asking for a fresh token after a 401 gets this one.
  func recent(at now: Date) -> Bool { now.timeIntervalSince(issuedAt) < 10 }
}

/// The durable record of one two-phase signup (Android `PendingSignupOperation`).
struct SignupOperation: Codable, Equatable {
  let provider: String
  let pendingToken: String
  let completionID: String
  let installationID: String
  let expiresIn: Int
  /// Saved before the first completion request is sent, then never changed.
  var nickname: String?
  /// Saved after the refresh credential is stored, before confirmation is sent.
  var confirmationAttempted: Bool = false
}

/// The stored refresh credential. `rotation` is saved before a refresh is sent, so a lost
/// answer is retried as the same logical rotation and the server returns the same successor.
struct StoredRefresh: Codable, Equatable {
  let token: String
  var rotation: String?
}
