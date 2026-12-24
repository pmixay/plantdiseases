import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Answers recorded from the account service itself (its pytest harness, mock providers),
/// with the opaque tokens shortened.
enum AccountSamples {
  static let device = """
    {"session_id":"764d4e5f-201a-47ba-af34-155c86434332","installation_id":"5babdc57-3002-40af-91a4-e7bfd572d151","device_label":"Android device","created_at":"2030-01-02T03:04:05Z","last_used_at":"2030-01-02T03:04:05Z","idle_expires_at":"2030-02-01T03:04:05Z","absolute_expires_at":"2030-07-01T03:04:05Z","current":true}
    """

  static func session(
    status: String = "authenticated", access: String = "access-1", refresh: String = "refresh-1",
    nickname: String = "Fern_42", expiresIn: Int = 900
  ) -> String {
    """
    {"status":"\(status)","access_token":"\(access)","refresh_token":"\(refresh)","token_type":"Bearer","expires_in":\(expiresIn),"profile":{"nickname":"\(nickname)","community_actor_id":"60d50f78-7688-495f-87fe-5b58e7d318fd"},"session":\(device)}
    """
  }

  static let register = """
    {"status":"verification_required","provider":"email","pending_signup_token":"GrAAYyBOIPBqRYvJYcBt","expires_in":900}
    """
  static let verify = """
    {"status":"profile_required","provider":"email","pending_signup_token":"GrAAYyBOIPBqRYvJYcBt","expires_in":600}
    """
  static let me = """
    {"nickname":"Fern_42","community_actor_id":"60d50f78-7688-495f-87fe-5b58e7d318fd","primary_provider":{"provider":"email","display_name":"Email","avatar_url":null,"refreshed_at":"2030-01-02T03:04:05Z"},"linked_providers":[{"provider":"email","refreshed_at":"2030-01-02T03:04:05Z"}],"nickname_changed_at":"2030-01-02T03:04:05Z","created_at":"2030-01-02T03:04:05Z","updated_at":"2030-01-02T03:04:05Z","state":"active"}
    """
  static let sessions = """
    {"sessions":[{"session_id":"ed9c7046-d523-4127-ba01-8f744105dbf5","installation_id":"5babdc57-3002-40af-91a4-e7bfd572d151","device_label":"Android device","created_at":"2030-01-02T03:04:05Z","last_used_at":"2030-01-02T03:04:05Z","idle_expires_at":"2030-02-01T03:04:05Z","absolute_expires_at":"2030-07-01T03:04:05Z","current":false},\(device)]}
    """
  static let entitlements = """
    {"plan":"plus","status":"active","valid_until":"2027-01-14T00:00:00.123456Z","auto_renewing":false,"billing_available":false,"billing_external_id":"b8b1b300-2dcf-423b-bbcf-3b459d1c9b23","products":[],"rustore_restore_products":[],"rustore_active":false,"quota_policy_version":"launch-2026-11-v3","quotas":[{"feature":"care_plan","daily_limit":60,"remaining":58,"reset_at":"2026-12-15T00:00:00Z"},{"feature":"gamma_analysis","daily_limit":30,"remaining":29,"reset_at":"2026-12-15T00:00:00Z"},{"feature":"frontier_analysis","daily_limit":10,"remaining":10,"reset_at":"2026-12-15T00:00:00Z"},{"feature":"plant_identification","daily_limit":60,"remaining":60,"reset_at":"2026-12-15T00:00:00Z"},{"feature":"ai_doctor","daily_limit":30,"remaining":30,"reset_at":"2026-12-15T00:00:00Z"},{"feature":"live_scan","daily_limit":7,"remaining":6,"reset_at":"2026-12-15T00:00:00Z"}]}
    """
  static let reauth = #"{"reauth_token":"7SyiJPb9_WI9-7aAQkfG","scope":"deletion","expires_in":300}"#
  static let reset = #"{"status":"code_sent_if_registered","expires_in":900}"#
  static let resetWithToken =
    #"{"status":"code_sent_if_registered","expires_in":900,"reset_token":"tok-1"}"#
  static let nickname =
    #"{"nickname":"Fern_43","access_token":"access-nick","token_type":"Bearer","expires_in":900}"#
  static let deletion = #"{"status":"deletion_pending"}"#
  static func error(_ code: String) -> String { #"{"error":{"code":"\#(code)"}}"# }
  static let achievements = """
    {"author_token":"ca0123456789abcdef0123456789ab","nickname":"Fern_42","avatar_version":1734170000123,"level":2,"level_name":"Sprout","leaves":14,"next_level_leaves":40,"stats":{"accepted_answers":1,"plants_saved":0,"labels_taught":0},"earned":1,"total":30,"achievements":[],"discount":{"achievements":0,"percent":0,"per_achievement":2,"cap":40,"unlocks_at":null,"frozen":false},"can_mark_not_helpful":true}
    """
  static let avatar = #"{"author_token":"ca0123456789abcdef0123456789ab","avatar_version":1734170000999,"size":512}"#
}

final class AccountModelTests: XCTestCase {
  private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
  }

  func testSignInAnswers() throws {
    let session = try decode(AuthAnswer.self, AccountSamples.session())
    guard case .session(let s) = session.outcome else { return XCTFail("no session") }
    XCTAssertEqual(s.profile.nickname, "Fern_42")
    XCTAssertEqual(s.sessionID, "764d4e5f-201a-47ba-af34-155c86434332")
    XCTAssertEqual(s.expiresIn, 900)
    let provisional = try decode(
      AuthAnswer.self, AccountSamples.session(status: "confirmation_required"))
    XCTAssertNotNil(provisional.outcome)
    let register = try decode(AuthAnswer.self, AccountSamples.register)
    XCTAssertEqual(
      register.outcome,
      .verificationRequired(PendingToken(provider: "email", token: "GrAAYyBOIPBqRYvJYcBt", expiresIn: 900)))
    let verify = try decode(AuthAnswer.self, AccountSamples.verify)
    guard case .profileRequired(let pending) = verify.outcome else { return XCTFail() }
    XCTAssertEqual(pending.expiresIn, 600)
    XCTAssertNil(try decode(AuthAnswer.self, #"{"status":"something_new"}"#).outcome)
  }

  func testProfileAnswers() throws {
    let me = try decode(AccountMe.self, AccountSamples.me)
    XCTAssertEqual(me.providers, ["email"])
    let changed = try XCTUnwrap(AccountDate.parse("2030-01-02T03:04:05Z"))
    XCTAssertEqual(me.nicknameLockedUntil(now: changed), changed.addingTimeInterval(30 * 86_400))
    XCTAssertNil(me.nicknameLockedUntil(now: changed.addingTimeInterval(31 * 86_400)))
    let list = try decode(DeviceList.self, AccountSamples.sessions)
    XCTAssertEqual(list.sessions.map(\.current), [false, true])
    XCTAssertNotNil(list.sessions[0].lastUsed)
    let entitlements = try decode(Entitlements.self, AccountSamples.entitlements)
    XCTAssertEqual(entitlements.tier, .plus)
    XCTAssertEqual(entitlements.orderedQuotas.map(\.feature), PlanCatalog.featureOrder)
    XCTAssertEqual(entitlements.orderedQuotas.suffix(2).map(\.remaining), [58, 6])
    XCTAssertNotNil(entitlements.valid_until.flatMap(AccountDate.parse))
    XCTAssertEqual(try decode(ReauthAnswer.self, AccountSamples.reauth).reauth_token, "7SyiJPb9_WI9-7aAQkfG")
    XCTAssertEqual(try decode(PasswordResetAnswer.self, AccountSamples.reset).expires_in, 900)
    XCTAssertNil(try decode(PasswordResetAnswer.self, AccountSamples.reset).reset_token)
    XCTAssertEqual(
      try decode(PasswordResetAnswer.self, AccountSamples.resetWithToken).reset_token, "tok-1")
    XCTAssertEqual(try decode(NicknameAnswer.self, AccountSamples.nickname).nickname, "Fern_43")
    XCTAssertEqual(try decode(DeletionAnswer.self, AccountSamples.deletion).status, "deletion_pending")
    let community = try decode(CommunitySelf.self, AccountSamples.achievements)
    XCTAssertEqual(community.avatar_version, 1_734_170_000_123)
    XCTAssertEqual(try decode(AvatarUpload.self, AccountSamples.avatar).size, 512)
    XCTAssertEqual(
      AccountError.from(status: 409, body: Data(AccountSamples.error("nickname_taken").utf8)),
      .server(409, "nickname_taken"))
  }

  func testUnknownPlanIsFree() throws {
    let e = try decode(Entitlements.self, #"{"plan":"gold"}"#)
    XCTAssertEqual(e.tier, .free)
    XCTAssertTrue(PlanTier.free < .plus && PlanTier.plus < .pro)
  }
}

final class AccountRequestTests: XCTestCase {
  private func body(_ request: URLRequest) throws -> [String: String] {
    let json = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
    return try XCTUnwrap(json as? [String: String])
  }

  func testSignInRequests() throws {
    let login = AccountAPI.login(email: " a@b.co ", password: "pw secret", installation: "inst")
    XCTAssertEqual(login.url?.absoluteString, "https://pdis.arbuz.lol/id/v1/auth/email/login")
    XCTAssertEqual(login.httpMethod, "POST")
    XCTAssertEqual(try body(login), ["email": "a@b.co", "password": "pw secret", "installation_id": "inst"])
    XCTAssertNil(login.value(forHTTPHeaderField: "Authorization"))
    XCTAssertEqual(login.value(forHTTPHeaderField: "Content-Type"), "application/json")
    XCTAssertEqual(
      try body(AccountAPI.verify(pending: "p", code: " 123456 ", installation: "i")),
      ["pending_signup_token": "p", "code": "123456", "installation_id": "i"])
    XCTAssertEqual(
      AccountAPI.register(email: "a@b.co", password: "x", installation: "i").url?.path,
      "/id/v1/auth/email/register")
    let reset = try JSONSerialization.jsonObject(
      with: XCTUnwrap(AccountAPI.resetRequest(email: " a@b.co").httpBody))
    XCTAssertEqual(reset as? NSDictionary, ["email": "a@b.co", "with_token": true])
    XCTAssertEqual(
      try body(
        AccountAPI.resetConfirm(email: "a@b.co", code: "123456", newPassword: "newpass12", token: "t")),
      ["email": "a@b.co", "code": "123456", "new_password": "newpass12", "reset_token": "t"])
    // A code asked for before the token (or typed in later for another address) goes without it.
    XCTAssertEqual(
      try body(
        AccountAPI.resetConfirm(email: "a@b.co", code: "123456", newPassword: "newpass12", token: nil)),
      ["email": "a@b.co", "code": "123456", "new_password": "newpass12"])
    XCTAssertEqual(
      try body(AccountAPI.yandexExchange(providerToken: "y0_token", installation: "i")),
      ["provider_access_token": "y0_token", "installation_id": "i"])
    XCTAssertEqual(
      try body(AccountAPI.refresh("r", rotation: "rot")), ["refresh_token": "r", "rotation_id": "rot"])
    XCTAssertEqual(try body(AccountAPI.logout("r")), ["refresh_token": "r"])
  }

  func testSignupRequests() throws {
    let op = SignupOperation(
      provider: "email", pendingToken: "p", completionID: "c", installationID: "i", expiresIn: 600)
    XCTAssertEqual(
      try body(AccountAPI.completeSignup(op, nickname: "Fern")),
      ["pending_signup_token": "p", "completion_id": "c", "nickname": "Fern", "installation_id": "i"])
    for request in [AccountAPI.confirmSignup(op), AccountAPI.cancelSignup(op)] {
      XCTAssertEqual(
        try body(request), ["pending_signup_token": "p", "completion_id": "c", "installation_id": "i"])
    }
    XCTAssertEqual(AccountAPI.confirmSignup(op).url?.path, "/id/v1/auth/signup/confirm")
    XCTAssertEqual(AccountAPI.cancelSignup(op).url?.path, "/id/v1/auth/signup/cancel")
  }

  func testMemberRequests() throws {
    let me = AccountAPI.me("tok")
    XCTAssertEqual(me.httpMethod, "GET")
    XCTAssertEqual(me.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    XCTAssertEqual(AccountAPI.entitlements("t").url?.path, "/id/v1/entitlements")
    let revoke = AccountAPI.revokeSession("s-1", token: "t")
    XCTAssertEqual(revoke.httpMethod, "DELETE")
    XCTAssertEqual(revoke.url?.path, "/id/v1/auth/sessions/s-1")
    let nick = AccountAPI.nickname("Fern", token: "t")
    XCTAssertEqual(nick.httpMethod, "PATCH")
    XCTAssertEqual(try body(nick), ["nickname": "Fern"])
    XCTAssertEqual(
      try body(AccountAPI.emailReauth(password: "pw", token: "t")),
      ["password": "pw", "scope": "deletion"])
    let delete = AccountAPI.deleteAccount(reauth: "r", token: "t")
    XCTAssertEqual(delete.httpMethod, "DELETE")
    XCTAssertEqual(delete.url?.path, "/id/v1/me")
    XCTAssertEqual(try body(delete), ["reauth_token": "r"])
    XCTAssertEqual(delete.value(forHTTPHeaderField: "Authorization"), "Bearer t")
    // Account calls never carry a secret in the URL.
    for request in [me, revoke, nick, delete] { XCTAssertNil(request.url?.query) }
  }

  func testCommunityProfileRequests() throws {
    XCTAssertEqual(CommunityProfileAPI.me().url?.path, "/api/community/me/achievements")
    XCTAssertEqual(
      CommunityProfileAPI.avatarURL(author: "ca0123", version: 7)?.absoluteString,
      "https://pdis.arbuz.lol/api/community/avatars/ca0123?v=7")
    XCTAssertNil(CommunityProfileAPI.avatarURL(author: "../me", version: nil))
    let upload = CommunityProfileAPI.uploadAvatar(Data([0xff, 0xd8, 0xff, 0xd9]))
    XCTAssertEqual(upload.httpMethod, "PUT")
    XCTAssertTrue(upload.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data") == true)
    let text = String(decoding: try XCTUnwrap(upload.httpBody), as: UTF8.self)
    XCTAssertTrue(text.contains("name=\"image\"; filename=\"avatar.jpg\""))
    XCTAssertEqual(CommunityProfileAPI.deleteAvatar().httpMethod, "DELETE")
    XCTAssertTrue(API.scoped(upload))
  }
}

final class AccountPolicyTests: XCTestCase {
  func testEmail() {
    for valid in ["a@b.co", " Garden.Fern@Example.COM ", "x+tag@mail.example.org", "name@пример.рф", "a@b.co."] {
      XCTAssertTrue(AccountPolicy.emailIsValid(valid), valid)
    }
    for invalid in ["", "a", "a@b", "a@@b.co", ".a@b.co", "a.@b.co", "a..b@c.co", "a@-b.co", "a@b_c.co", "имя@b.co", "a b@c.co"] {
      XCTAssertFalse(AccountPolicy.emailIsValid(invalid), invalid)
    }
    XCTAssertFalse(AccountPolicy.emailIsValid(String(repeating: "a", count: 65) + "@b.co"))
  }

  func testPunycode() {
    XCTAssertEqual(Punycode.domainToASCII("пример.рф"), "xn--e1afmkfd.xn--p1ai")
    XCTAssertEqual(Punycode.domainToASCII("Bücher.example"), "xn--bcher-kva.example")
    XCTAssertEqual(Punycode.encode("münchen"), "mnchen-3ya")
  }

  func testPasswordAndCode() {
    XCTAssertFalse(AccountPolicy.passwordIsValid("1234567"))
    XCTAssertTrue(AccountPolicy.passwordIsValid("12345678"))
    XCTAssertTrue(AccountPolicy.passwordIsValid("🌿🌿🌿🌿🌿🌿🌿🌿"))
    XCTAssertFalse(AccountPolicy.passwordIsValid(String(repeating: "a", count: 129)))
    XCTAssertTrue(AccountPolicy.codeIsValid(" 012345 "))
    XCTAssertFalse(AccountPolicy.codeIsValid("12345"))
    XCTAssertFalse(AccountPolicy.codeIsValid("12345a"))
    XCTAssertFalse(AccountPolicy.codeIsValid("١٢٣٤٥٦"))
    XCTAssertEqual(AccountPolicy.credentialIssue(email: "bad", password: "12345678")?.0, .email)
    XCTAssertEqual(AccountPolicy.credentialIssue(email: "a@b.co", password: "short")?.1, .passwordInvalid)
    XCTAssertNil(AccountPolicy.credentialIssue(email: "a@b.co", password: "long enough"))
    XCTAssertEqual(AccountPolicy.newPasswordIssue("long enough", confirm: "long enougH")?.0, .confirm)
  }

  func testNickname() {
    for ok in ["Fern_42", "Фиалка", "abc", "ＦＥＲＮ", String(repeating: "a", count: 24)] {
      XCTAssertNil(AccountPolicy.nicknameIssue(ok), ok)
    }
    XCTAssertEqual(AccountPolicy.nicknameIssue("  "), .nicknameRequired)
    for bad in ["ab", "Fernфиалка", "123", "fern leaf", "fern-leaf", "Admin", "МОДЕРАТОР", "日本語", String(repeating: "a", count: 25)] {
      XCTAssertEqual(AccountPolicy.nicknameIssue(bad), .nicknameInvalid, bad)
    }
  }

  func testMessages() {
    XCTAssertEqual(AccountMessage.of(.server(401, "invalid_credentials"), action: .signIn), .credentials)
    XCTAssertEqual(AccountMessage.of(.server(401, "invalid_credentials"), action: .other), .generic)
    XCTAssertEqual(AccountMessage.of(.server(409, "registration_unavailable"), action: .register), .registration)
    XCTAssertEqual(AccountMessage.of(.server(401, "reauth_required"), action: .reauth), .reauthPassword)
    XCTAssertEqual(AccountMessage.of(.server(429, nil)), .rateLimited)
    XCTAssertEqual(AccountMessage.of(.server(503, "email_auth_unavailable")), .emailUnavailable)
    XCTAssertEqual(AccountMessage.of(.server(502, nil)), .retryOnline)
    XCTAssertEqual(AccountMessage.of(.network), .retryOnline)
    XCTAssertEqual(AccountMessage.of(.server(409, "nickname_taken")), .nicknameTaken)
    XCTAssertEqual(AccountMessage.of(.server(400, "invalid_code")), .invalidCode)
    XCTAssertEqual(AccountMessage.nicknameTaken.resource, "account_error_nickname_taken")
    let all: [AccountMessage] = [
      .emailInvalid, .passwordInvalid, .passwordsDiffer, .codeInvalid, .nicknameRequired,
      .nicknameInvalid, .nicknameTaken, .nicknameCooldown, .credentials, .registration,
      .reauthPassword, .rateLimited, .emailUnavailable, .deletionPending, .invalidCode,
      .codeExpired, .alreadyRegistered, .providerUnavailable, .identityLinked, .retryOnline,
      .generic, .logoutNotDurable, .alreadyConfirmed, .unavailable, .signedOut, .cancelled,
      .resetDone,
    ]
    // Every message Android has is read from Android's strings, in both languages.
    let strings = try? GeneratedResources.strings()
    for message in all {
      guard let name = message.resource else {
        // The project's text rules: no middle dot, bullet, em or en dash in UI text.
        for ru in [false, true] {
          let text = message.fallback(ru: ru)
          XCTAssertFalse(text.isEmpty)
          XCTAssertNil(text.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{00B7}\u{2022}\u{2014}\u{2013}")), text)
        }
        continue
      }
      if let strings {
        XCTAssertNotNil(strings.en.strings[name], name)
        XCTAssertNotNil(strings.ru.strings[name], name)
      }
    }
    XCTAssertNotNil(strings, "the Android resources could not be generated")
  }

  func testErrorClasses() {
    XCTAssertTrue(AccountError.server(401, "refresh_expired").endsSession)
    XCTAssertTrue(AccountError.server(409, "deletion_pending").endsSession)
    XCTAssertFalse(AccountError.server(409, "nickname_taken").endsSession)
    XCTAssertFalse(AccountError.server(503, nil).endsSession)
    XCTAssertTrue(AccountError.server(503, nil).isTransient)
    XCTAssertTrue(AccountError.server(429, "rate_limited").isTransient)
    XCTAssertTrue(AccountError.network.isTransient)
    XCTAssertTrue(AccountError.server(401, "session_revoked").isSessionRejection)
    XCTAssertFalse(AccountError.server(401, "reauth_required").isSessionRejection)
    XCTAssertEqual(AccountError.from(URLError(.timedOut)), .network)
  }
}

final class AccountStateTests: XCTestCase {
  let profile = AccountProfile(nickname: "Fern", community_actor_id: "a")

  func testReducer() {
    var phase = AccountPhase.restoring
    phase = AccountReducer.reduce(phase, .refreshFailed(.network))
    XCTAssertEqual(phase, .unavailable)
    phase = AccountReducer.reduce(phase, .refreshFailed(.server(429, "rate_limited")))
    XCTAssertEqual(phase, .unavailable)
    phase = AccountReducer.reduce(phase, .refreshFailed(.server(401, "refresh_reused")))
    XCTAssertEqual(phase, .guest)
    XCTAssertEqual(AccountReducer.reduce(.guest, .nicknameChanged("X")), .guest)
    phase = AccountReducer.reduce(phase, .signedIn(profile))
    XCTAssertEqual(phase.member?.nickname, "Fern")
    phase = AccountReducer.reduce(phase, .nicknameChanged("Leaf"))
    XCTAssertEqual(phase.member?.nickname, "Leaf")
    XCTAssertEqual(AccountReducer.reduce(phase, .pendingSignup(nickname: "N")), .profileRequired(nickname: "N"))
    XCTAssertEqual(AccountReducer.reduce(phase, .signedOut), .guest)
    let step = VerificationStep(email: "a@b.co", pendingToken: "p", expiresIn: 900, installationID: "i")
    XCTAssertEqual(AccountReducer.reduce(.guest, .verificationSent(step)), .verification(step))
    XCTAssertEqual(step.minutes, 15)
  }

  func testSignupDecisions() {
    XCTAssertEqual(SignupDecision.of(.server(409, "nickname_taken"), confirmationAttempted: false), .reopenNickname)
    XCTAssertEqual(SignupDecision.of(.server(409, "nickname_taken"), confirmationAttempted: true), .keep)
    XCTAssertEqual(SignupDecision.of(.server(401, "pending_signup_expired"), confirmationAttempted: false), .reconcile)
    XCTAssertEqual(SignupDecision.of(.server(409, "signup_completion_expired"), confirmationAttempted: true), .reconcile)
    XCTAssertEqual(SignupDecision.of(.server(409, "signup_completion_cancelled"), confirmationAttempted: false), .abandon)
    XCTAssertEqual(SignupDecision.of(.server(409, "signup_completion_conflict"), confirmationAttempted: false), .abandon)
    XCTAssertEqual(SignupDecision.of(.network, confirmationAttempted: false), .keep)
    XCTAssertEqual(SignupDecision.of(.server(500, nil), confirmationAttempted: true), .keep)
  }

  func testAccessTokenClock() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let token = AccessToken("t", expiresIn: 900, now: start)
    XCTAssertTrue(token.usable(at: start))
    XCTAssertTrue(token.usable(at: start.addingTimeInterval(839)))
    XCTAssertFalse(token.usable(at: start.addingTimeInterval(840)))
    XCTAssertTrue(token.recent(at: start.addingTimeInterval(9)))
    XCTAssertFalse(token.recent(at: start.addingTimeInterval(10)))
    XCTAssertFalse(AccessToken("t", expiresIn: 30, now: start).usable(at: start))
  }
}

final class AccountYandexTests: XCTestCase {
  private let scheme = "yx2b439944bb4c4e33b85e20290aca6c7f"

  func testAuthorizeMatchesTheAndroidLibrary() throws {
    let attempt = YandexOAuth.Attempt(state: "s1")
    let parts = try XCTUnwrap(URLComponents(url: attempt.authorizeURL, resolvingAgainstBaseURL: false))
    let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(parts.host, "oauth.yandex.ru")
    XCTAssertEqual(parts.path, "/authorize")
    XCTAssertEqual(query["response_type"], "token")
    XCTAssertEqual(query["client_id"], "2b439944bb4c4e33b85e20290aca6c7f")
    // `yx%s:///auth/finish?platform=android` in authsdk 3.2.1, the version in android/app/build.gradle.kts.
    XCTAssertEqual(query["redirect_uri"], scheme + ":///auth/finish?platform=android")
    XCTAssertEqual(query["state"], "s1")
    XCTAssertEqual(YandexOAuth.callbackScheme, scheme)
    XCTAssertEqual(YandexOAuth.Attempt().state.count, 22)
    XCTAssertNotEqual(YandexOAuth.Attempt().state, YandexOAuth.Attempt().state)
  }

  func testTokenFromTheRedirect() throws {
    let attempt = YandexOAuth.Attempt(state: "s1")
    func url(_ tail: String) throws -> URL {
      try XCTUnwrap(URL(string: scheme + ":///auth/finish?platform=android" + tail))
    }
    XCTAssertEqual(
      try attempt.token(from: url("#access_token=y0_AgAAAA&token_type=bearer&expires_in=31536000&state=s1")),
      "y0_AgAAAA")
    XCTAssertEqual(try attempt.token(from: url("#state=s1&access_token=y0%5Fb")), "y0_b")
    // Another attempt's answer, a refusal, an answer without a token, another app's scheme.
    XCTAssertThrowsError(try attempt.token(from: url("#access_token=y0_AgAAAA&state=other"))) {
      XCTAssertEqual($0 as? AccountError, .invalid)
    }
    XCTAssertThrowsError(try attempt.token(from: url("#state=s1&error=access_denied"))) {
      XCTAssertEqual($0 as? AccountError, .cancelled)
    }
    XCTAssertThrowsError(try attempt.token(from: url("&error=access_denied&state=s1"))) {
      XCTAssertEqual($0 as? AccountError, .cancelled)
    }
    XCTAssertThrowsError(try attempt.token(from: url("#state=s1&error=invalid_scope")))
    XCTAssertThrowsError(try attempt.token(from: url("#state=s1"))) {
      XCTAssertEqual($0 as? AccountError, .invalid)
    }
    XCTAssertThrowsError(
      try attempt.token(from: XCTUnwrap(URL(string: "plantdiseases://oauth/yandex#access_token=t&state=s1"))))
  }

  func testRedirectIsTheOneInTheAndroidLibrary() throws {
    // The library version the Android app builds with must still be the one this was read from.
    let gradle = try String(
      contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("android/app/build.gradle.kts"), encoding: .utf8)
    XCTAssertTrue(gradle.contains("com.yandex.android:authsdk:3.2.1"), "re-read the library's redirect")
    XCTAssertTrue(gradle.contains("val yandexClientId = \"" + YandexOAuth.clientID + "\""))
  }
}

final class AccountContentTests: XCTestCase {
  private var repo: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
  }

  func testPlanCatalogFromRepository() throws {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", repo.appendingPathComponent("ios/android_content.py").path]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    let catalog = try PlanCatalog.decode(data)
    // The prices are the catalogue's, read here from the same file.
    let properties = try String(
      contentsOf: repo.appendingPathComponent(
        "account-server/app/billing/subscription_catalog.properties"), encoding: .utf8)
    var table = [String: String]()
    for line in properties.split(separator: "\n") where line.contains("=") {
      let kv = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
      table[kv[0]] = kv[1]
    }
    XCTAssertEqual(catalog.currency, table["currency"])
    XCTAssertEqual(catalog.prices["plus"]?.month, Int(table["plus.month"] ?? ""))
    XCTAssertEqual(catalog.prices["pro"]?.year, Int(table["pro.year"] ?? ""))
    XCTAssertEqual(
      catalog.price(.plus, yearly: false), Decimal(Int(table["plus.month"] ?? "") ?? 0) / 100)
    XCTAssertNil(catalog.price(.free, yearly: false))
    XCTAssertEqual(catalog.features, PlanCatalog.featureOrder)
    // Plus is twice Free and Pro twice Plus (entitlements.py), and Free beats a guest. Live
    // scans have their own ladder.
    XCTAssertEqual([.free, .plus, .pro].map { catalog.limit($0, "live_scan") }, [3, 7, 15])
    XCTAssertEqual(catalog.guest?["live_scan"], 1)
    for feature in catalog.features {
      let free = try XCTUnwrap(catalog.limit(.free, feature))
      if feature != "live_scan" {
        XCTAssertEqual(catalog.limit(.plus, feature), free * 2)
        XCTAssertEqual(catalog.limit(.pro, feature), free * 4)
      }
      XCTAssertLessThan(try XCTUnwrap(catalog.guest?[feature]), free)
    }
    XCTAssertFalse(catalog.paymentsOpen)
    // Plus and Pro are hidden in 2.0 and come back in 2.1 (Android ProUi.ENABLED).
    XCTAssertFalse(catalog.plansOffered)
  }

  func testCommunityRulesFromRepository() throws {
    let html = try String(
      contentsOf: repo.appendingPathComponent("android/app/src/main/assets/community_rules.html"),
      encoding: .utf8)
    let blocks = RulesParser.parse(html)
    XCTAssertEqual(blocks.first?.kind, .title)
    XCTAssertEqual(blocks.first?.text(ru: false), "Community Rules")
    XCTAssertEqual(blocks.first?.text(ru: true), "Правила сообщества")
    XCTAssertEqual(blocks[1].kind, .updated)
    XCTAssertEqual(blocks.filter { $0.kind == .bullet }.count, html.components(separatedBy: "<li").count - 1)
    XCTAssertEqual(blocks.filter { $0.kind == .heading }.count, 6)
    XCTAssertTrue(blocks.contains { $0.kind == .heading && $0.text(ru: false) == "What is not allowed" })
    let report = try XCTUnwrap(blocks.first { $0.text(ru: false).hasPrefix("Report is on every post") })
    XCTAssertEqual(report.en.first, RulesBlock.Run(text: "Report", bold: true))
    XCTAssertEqual(report.ru.first?.text, "Пожаловаться")
    let mail = try XCTUnwrap(blocks.first { $0.en.contains { $0.link != nil } })
    XCTAssertEqual(mail.en.first?.link?.scheme, "mailto")
    for block in blocks {
      for ru in [false, true] {
        XCTAssertFalse(block.text(ru: ru).contains("<"), block.text(ru: ru))
        XCTAssertFalse(block.text(ru: ru).isEmpty)
      }
    }
  }

  func testRunsMarkup() {
    XCTAssertEqual(
      RulesParser.runs("Use <b>Report</b> or\n   <a href=\"https://x.example/a?b=1&amp;c=2\">this&nbsp;link</a>."),
      [
        .init(text: "Use "), .init(text: "Report", bold: true), .init(text: " or "),
        .init(text: "this\u{00A0}link", link: URL(string: "https://x.example/a?b=1&c=2")),
        .init(text: "."),
      ])
  }
}
