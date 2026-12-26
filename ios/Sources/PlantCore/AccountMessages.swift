import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A refused or failed account request.
enum AccountError: Error, Equatable {
  /// The service answered with an error status and its `error.code`.
  case server(Int, String?)
  /// No answer: offline, timed out, or the connection dropped.
  case network
  /// The action needs a signed-in member and there is none.
  case signedOut
  /// The account cannot be trusted right now (a refresh failed for a transient reason).
  case unavailable
  /// The answer did not have the expected shape.
  case invalid
  /// The Keychain refused to keep or remove a credential.
  case storage
  /// Signed out on this phone, but the server revocation could neither run nor be queued.
  case logoutNotDurable
  /// The account had already been created when the user tried to finish or cancel it.
  case signupAlreadyConfirmed
  /// A signup is in progress; it must be finished or cancelled first.
  case signupInProgress
  /// The user closed the Yandex page.
  case cancelled

  var code: String? {
    if case .server(_, let code) = self { return code }
    return nil
  }
  var status: Int? {
    if case .server(let status, _) = self { return status }
    return nil
  }

  /// Network trouble, a server error or a rate limit: the request may work later.
  var isTransient: Bool {
    switch self {
    case .network: return true
    case .server(let status, _): return status >= 500 || status == 429 || status == 408
    default: return false
    }
  }

  /// A 401 that says the access token or its session is no longer valid (as opposed to a
  /// wrong password on a reauthentication, which is also a 401).
  var isSessionRejection: Bool {
    guard case .server(401, let code) = self else { return false }
    return code == nil || code == "auth_required" || code == "session_revoked"
  }

  /// A refresh failure after which the stored credential can never work again.
  var endsSession: Bool {
    switch self {
    case .server(401, _): return true
    case .server(409, let code): return code == "deletion_pending" || code == "signup_confirmation_required"
    default: return false
    }
  }

  static func from(status: Int, body: Data) -> AccountError {
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let code = (json?["error"] as? [String: Any])?["code"] as? String
    return .server(status, code)
  }

  static func from(_ error: Error) -> AccountError {
    if let error = error as? AccountError { return error }
    if error is URLError { return .network }
    if error is DecodingError { return .invalid }
    return .network
  }
}

/// The step a failure happened in: some codes read differently per step (Android
/// `emailAuthErrorMessage` and `accountErrorMessage`).
enum AccountAction {
  case signIn, register, verify, resetRequest, resetConfirm, nickname, profile, reauth, other
}

/// Every account message the app shows. The wording is Android's: `resource` names the
/// string in `res/values/strings.xml` (and `values-ru`), which the screens read through the
/// Android resources bridge. Only a message Android has no string for keeps its own text.
enum AccountMessage: Equatable {
  case emailInvalid, passwordInvalid, passwordsDiffer, codeInvalid, nicknameRequired
  case nicknameInvalid, nicknameTaken, nicknameCooldown
  case credentials, registration, reauthPassword
  case rateLimited, emailUnavailable, deletionPending, invalidCode, codeExpired
  case alreadyRegistered, providerUnavailable, identityLinked, retryOnline, generic
  case logoutNotDurable, alreadyConfirmed, unavailable, signedOut, cancelled
  case resetDone

  /// The Android string of the message, nil for the one text Android does not have.
  var resource: String? {
    switch self {
    case .emailInvalid: return "account_email_invalid"
    case .passwordInvalid: return "account_password_invalid"
    case .passwordsDiffer: return "email_auth_passwords_do_not_match"
    case .codeInvalid: return "email_auth_code_invalid"
    case .nicknameRequired: return "account_nickname_required"
    case .nicknameInvalid: return "account_error_nickname_invalid"
    case .nicknameTaken: return "account_error_nickname_taken"
    case .nicknameCooldown: return "account_error_nickname_cooldown"
    case .credentials: return "account_error_email_credentials"
    case .registration: return "account_error_email_registration"
    case .reauthPassword: return "account_error_email_reauth"
    case .rateLimited: return "email_auth_error_rate_limited"
    case .emailUnavailable: return "email_auth_error_unavailable"
    case .deletionPending: return "email_auth_error_deletion_pending"
    case .invalidCode: return "email_auth_error_invalid_code"
    case .codeExpired: return "email_auth_error_code_expired"
    case .alreadyRegistered: return "email_auth_error_already_registered"
    case .providerUnavailable: return "account_error_provider_unavailable"
    case .identityLinked: return "account_error_identity_linked"
    case .retryOnline: return "account_error_retry_online"
    case .generic: return "account_error_generic"
    case .logoutNotDurable: return "account_error_logout_not_durable"
    case .alreadyConfirmed: return "account_signup_already_confirmed"
    case .unavailable: return "account_temporarily_unavailable"
    case .cancelled: return "account_oauth_cancelled"
    case .resetDone: return "email_auth_reset_done"
    case .signedOut: return nil
    }
  }

  /// The iPhone's own wording, used only when `resource` is nil.
  func fallback(ru: Bool) -> String {
    ru ? "Войдите, чтобы продолжить." : "Sign in to continue."
  }

  /// The message for a failed request in the given step.
  static func of(_ error: AccountError, action: AccountAction = .other) -> AccountMessage {
    switch error {
    case .network: return .retryOnline
    case .logoutNotDurable: return .logoutNotDurable
    case .signupAlreadyConfirmed: return .alreadyConfirmed
    case .unavailable: return .unavailable
    case .signedOut: return .signedOut
    case .cancelled: return .cancelled
    case .server(let status, let code): return of(status: status, code: code, action: action)
    default: return .generic
    }
  }

  private static func of(status: Int, code: String?, action: AccountAction) -> AccountMessage {
    switch code {
    case "rate_limited": return .rateLimited
    case "email_auth_unavailable": return .emailUnavailable
    case "deletion_pending": return .deletionPending
    case "identity_already_linked": return .identityLinked
    case "invalid_code": return .invalidCode
    case "pending_signup_expired", "pending_signup_replayed", "signup_completion_expired":
      return .codeExpired
    case "email_already_registered": return .alreadyRegistered
    case "invalid_password": return .passwordInvalid
    case "invalid_email": return .emailInvalid
    case "nickname_invalid": return .nicknameInvalid
    case "nickname_taken": return .nicknameTaken
    case "nickname_cooldown": return .nicknameCooldown
    case "provider_unavailable": return .providerUnavailable
    case "invalid_credentials": return action == .signIn ? .credentials : .generic
    case "invalid_registration", "registration_unavailable":
      return action == .register ? .registration : .generic
    case "reauth_required", "reauth_expired": return action == .reauth ? .reauthPassword : .generic
    default: return status == 429 ? .rateLimited : (status >= 500 ? .retryOnline : .generic)
    }
  }
}
