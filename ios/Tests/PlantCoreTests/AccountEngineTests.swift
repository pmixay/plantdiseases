import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A scripted account service. Each path answers from a queue; the last answer repeats.
/// Status -1 stands for a dropped connection.
@MainActor
final class FakeAccountService {
  struct Call {
    let path: String
    let method: String
    let body: [String: String]
    let bearer: String?
  }
  var answers = [String: [(Int, String)]]()
  private(set) var calls = [Call]()

  func on(_ path: String, _ answers: (Int, String)...) { self.answers[path] = answers }
  func calls(_ path: String) -> [Call] { calls.filter { $0.path == path } }

  func transport(_ request: URLRequest) async throws -> (Int, Data) {
    await Task.yield()
    let path = request.url!.path.replacingOccurrences(of: "/id/v1/", with: "")
    let json = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    calls.append(
      Call(
        path: path, method: request.httpMethod ?? "GET", body: (json as? [String: String]) ?? [:],
        bearer: request.value(forHTTPHeaderField: "Authorization")))
    guard var queue = answers[path], let next = queue.first else { return (404, "{}".data) }
    if queue.count > 1 {
      queue.removeFirst()
      answers[path] = queue
    }
    if next.0 < 0 { throw URLError(.notConnectedToInternet) }
    return (next.0, next.1.data)
  }
}

extension String {
  fileprivate var data: Data { Data(utf8) }
}

@MainActor
final class AccountEngineTests: XCTestCase {
  var server: FakeAccountService!
  var vault: MemoryVault!
  var now = Date(timeIntervalSince1970: 1_900_000_000)
  var engine: AccountEngine!

  override func setUp() async throws {
    server = FakeAccountService()
    vault = MemoryVault()
    now = Date(timeIntervalSince1970: 1_900_000_000)
    engine = AccountEngine(
      vault: vault, clock: { [unowned self] in self.now },
      transport: { [unowned self] in try await self.server.transport($0) })
  }

  private func stored() throws -> StoredRefresh? {
    try vault.items[.refresh].map { try JSONDecoder().decode(StoredRefresh.self, from: $0) }
  }
  private func signup() throws -> SignupOperation? {
    try vault.items[.signup].map { try JSONDecoder().decode(SignupOperation.self, from: $0) }
  }
  private func logouts() throws -> [String] {
    try vault.items[.logouts].map { try JSONDecoder().decode([String].self, from: $0) } ?? []
  }
  private func storeRefresh(_ token: String, rotation: String? = nil) throws {
    vault.items[.refresh] = try JSONEncoder().encode(StoredRefresh(token: token, rotation: rotation))
  }
  private func installation() -> String? { vault.items[.installation].map { String(decoding: $0, as: UTF8.self) } }

  // MARK: Restore and refresh

  func testRestoreWithoutCredentialIsGuestOffline() async {
    await engine.restore()
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertTrue(server.calls.isEmpty)
    let token = await engine.accessToken()
    XCTAssertNil(token)
  }

  func testRestoreRotatesAndKeepsTheSuccessor() async throws {
    try storeRefresh("refresh-0")
    server.on("auth/refresh", (200, AccountSamples.session(access: "access-1", refresh: "refresh-1")))
    await engine.restore()
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_42")
    XCTAssertEqual(try stored(), StoredRefresh(token: "refresh-1", rotation: nil))
    let call = try XCTUnwrap(server.calls("auth/refresh").first)
    XCTAssertEqual(call.body["refresh_token"], "refresh-0")
    XCTAssertNotNil(UUID(uuidString: call.body["rotation_id"] ?? ""))
    let token = await engine.accessToken()
    XCTAssertEqual(token, "access-1")
    XCTAssertEqual(server.calls("auth/refresh").count, 1)
  }

  func testTransientRefreshKeepsCredentialAndRotationID() async throws {
    try storeRefresh("refresh-0")
    server.on(
      "auth/refresh", (-1, ""), (503, AccountSamples.error("service_unavailable")),
      (429, AccountSamples.error("rate_limited")),
      (200, AccountSamples.session(refresh: "refresh-1")))
    await engine.restore()
    XCTAssertEqual(engine.phase, .unavailable)
    let rotation = try XCTUnwrap(try stored()?.rotation)
    XCTAssertEqual(try stored()?.token, "refresh-0")
    for _ in 0..<2 {
      let token = await engine.accessToken()
      XCTAssertNil(token)
      XCTAssertEqual(engine.phase, .unavailable)
    }
    let token = await engine.accessToken()
    XCTAssertEqual(token, "access-1")
    // Every attempt was the same logical rotation, so a lost answer cannot fork the family.
    XCTAssertEqual(Set(server.calls("auth/refresh").map { $0.body["rotation_id"] }), [rotation])
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_42")
  }

  func testReinstallRevokesInsteadOfRestoring() async throws {
    try storeRefresh("refresh-kept")
    server.on("auth/logout", (204, ""))
    await engine.forgetEarlierInstall()
    await engine.restore()
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertNil(try stored())
    XCTAssertEqual(server.calls("auth/logout").first?.body["refresh_token"], "refresh-kept")
    XCTAssertTrue(server.calls("auth/refresh").isEmpty)
    XCTAssertEqual(try logouts(), [])
  }

  func testDefinitiveRefreshFailureEndsSession() async throws {
    for answer in [
      (401, AccountSamples.error("refresh_expired")), (401, AccountSamples.error("refresh_reused")),
      (409, AccountSamples.error("deletion_pending")),
    ] {
      try await setUp()
      try storeRefresh("refresh-0")
      vault.items[.installation] = Data("old-installation".utf8)
      server.on("auth/refresh", answer)
      await engine.restore()
      XCTAssertEqual(engine.phase, .guest)
      XCTAssertNil(try stored())
      XCTAssertNotEqual(installation(), "old-installation")
    }
  }

  func testRefreshIsSingleFlight() async throws {
    try storeRefresh("refresh-0")
    server.on("auth/refresh", (200, AccountSamples.session(access: "access-1", refresh: "refresh-1")))
    await engine.restore()
    server.on("auth/refresh", (200, AccountSamples.session(access: "access-2", refresh: "refresh-2")))
    now = now.addingTimeInterval(60)
    // Three requests answered 401 at the same moment ask for a fresh token together.
    async let a = engine.accessToken(fresh: true)
    async let b = engine.accessToken(fresh: true)
    async let c = engine.accessToken(fresh: true)
    let tokens = await [a, b, c]
    XCTAssertEqual(tokens, ["access-2", "access-2", "access-2"])
    XCTAssertEqual(server.calls("auth/refresh").count, 2)
  }

  func testAccessTokenIsRenewedBeforeExpiry() async throws {
    try storeRefresh("refresh-0")
    server.on(
      "auth/refresh", (200, AccountSamples.session(access: "access-1", refresh: "refresh-1")),
      (200, AccountSamples.session(access: "access-2", refresh: "refresh-2")))
    await engine.restore()
    now = now.addingTimeInterval(839)
    var token = await engine.accessToken()
    XCTAssertEqual(token, "access-1")
    now = now.addingTimeInterval(2)
    token = await engine.accessToken()
    XCTAssertEqual(token, "access-2")
    XCTAssertEqual(server.calls("auth/refresh").last?.body["refresh_token"], "refresh-1")
  }

  // MARK: Email sign-in and the two-phase signup

  func testEmailSignIn() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    XCTAssertEqual(engine.phase.member?.community_actor_id, "60d50f78-7688-495f-87fe-5b58e7d318fd")
    XCTAssertEqual(try stored()?.token, "refresh-1")
    XCTAssertEqual(server.calls("auth/email/login").first?.body["installation_id"], installation())
  }

  func testWrongPasswordLeavesGuest() async throws {
    await engine.restore()
    server.on("auth/email/login", (401, AccountSamples.error("invalid_credentials")))
    do {
      try await engine.signIn(email: "fern@example.com", password: "wrong password")
      XCTFail("signed in")
    } catch {
      XCTAssertEqual(AccountMessage.of(AccountError.from(error), action: .signIn), .credentials)
    }
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertNil(try stored())
  }

  func testRegistrationToMember() async throws {
    server.on("auth/email/register", (200, AccountSamples.register))
    server.on("auth/email/verify", (200, AccountSamples.verify))
    server.on("auth/signup/complete", (201, AccountSamples.session(status: "confirmation_required")))
    server.on("auth/signup/confirm", (204, ""))
    try await engine.register(email: "fern@example.com", password: "correct horse")
    guard case .verification(let step) = engine.phase else { return XCTFail("\(engine.phase)") }
    XCTAssertEqual(step.minutes, 15)
    try await engine.verify(code: "123456")
    XCTAssertEqual(engine.phase, .profileRequired(nickname: nil))
    let op = try XCTUnwrap(try signup())
    XCTAssertEqual(op.installationID, step.installationID)
    try await engine.completeProfile(nickname: "Fern_42")
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_42")
    XCTAssertNil(try signup())
    XCTAssertEqual(try stored()?.token, "refresh-1")
    let complete = try XCTUnwrap(server.calls("auth/signup/complete").first)
    XCTAssertEqual(complete.body["completion_id"], op.completionID)
    XCTAssertEqual(complete.body["pending_signup_token"], "GrAAYyBOIPBqRYvJYcBt")
    XCTAssertEqual(server.calls("auth/signup/confirm").first?.body["completion_id"], op.completionID)
  }

  func testAmbiguousCompletionIsRetriedExactly() async throws {
    server.on("auth/email/login", (200, AccountSamples.verify))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on(
      "auth/signup/complete", (-1, ""), (502, ""),
      (201, AccountSamples.session(status: "confirmation_required")))
    server.on("auth/signup/confirm", (204, ""))
    do {
      try await engine.completeProfile(nickname: "Fern_42")
      XCTFail("completed")
    } catch {
      XCTAssertEqual(error as? AccountError, .network)
    }
    // From now on the nickname is frozen.
    XCTAssertEqual(engine.phase, .profileRequired(nickname: "Fern_42"))
    try? await engine.completeProfile(nickname: "Something else")
    // A restart picks the same operation up.
    let restarted = AccountEngine(
      vault: vault, clock: { [unowned self] in self.now },
      transport: { [unowned self] in try await self.server.transport($0) })
    await restarted.restore()
    XCTAssertEqual(restarted.phase.member?.nickname, "Fern_42")
    let completions = server.calls("auth/signup/complete")
    XCTAssertEqual(completions.count, 3)
    XCTAssertEqual(Set(completions.map { $0.body["completion_id"] }).count, 1)
    XCTAssertEqual(Set(completions.map { $0.body["nickname"] }), ["Fern_42"])
  }

  func testTakenNicknameCanBeEdited() async throws {
    server.on("auth/email/login", (200, AccountSamples.verify))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    let completion = try XCTUnwrap(try signup()).completionID
    server.on(
      "auth/signup/complete", (409, AccountSamples.error("nickname_taken")),
      (201, AccountSamples.session(status: "confirmation_required", nickname: "Fern_43")))
    server.on("auth/signup/confirm", (204, ""))
    do {
      try await engine.completeProfile(nickname: "Fern_42")
      XCTFail("completed")
    } catch {
      XCTAssertEqual(AccountMessage.of(AccountError.from(error)), .nicknameTaken)
    }
    XCTAssertEqual(engine.phase, .profileRequired(nickname: nil))
    try await engine.completeProfile(nickname: "Fern_43")
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_43")
    XCTAssertEqual(server.calls("auth/signup/complete").map { $0.body["nickname"] }, ["Fern_42", "Fern_43"])
    XCTAssertEqual(Set(server.calls("auth/signup/complete").map { $0.body["completion_id"] }), [completion])
  }

  func testLostConfirmationIsRetriedAfterRestart() async throws {
    server.on("auth/email/login", (200, AccountSamples.verify))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("auth/signup/complete", (201, AccountSamples.session(status: "confirmation_required")))
    server.on("auth/signup/confirm", (-1, ""), (204, ""))
    try? await engine.completeProfile(nickname: "Fern_42")
    XCTAssertEqual(engine.phase, .profileRequired(nickname: "Fern_42"))
    XCTAssertEqual(try signup()?.confirmationAttempted, true)
    XCTAssertEqual(try stored()?.token, "refresh-1")
    await engine.restore()
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_42")
    XCTAssertEqual(server.calls("auth/signup/confirm").count, 2)
    XCTAssertTrue(server.calls("auth/refresh").isEmpty)
  }

  func testExpiredSignupIsReconciledWithARefresh() async throws {
    server.on("auth/email/login", (200, AccountSamples.verify))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("auth/signup/complete", (201, AccountSamples.session(status: "confirmation_required")))
    server.on("auth/signup/confirm", (-1, ""))
    try? await engine.completeProfile(nickname: "Fern_42")
    // The confirmation did commit, but its answer was lost and the window has passed.
    server.on("auth/signup/complete", (409, AccountSamples.error("signup_completion_expired")))
    server.on("auth/refresh", (200, AccountSamples.session(access: "access-2", refresh: "refresh-2")))
    try await engine.completeProfile(nickname: "Fern_42")
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_42")
    XCTAssertNil(try signup())
    XCTAssertEqual(try stored()?.token, "refresh-2")
  }

  func testCancelSignup() async throws {
    server.on("auth/email/login", (200, AccountSamples.verify))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    let op = try XCTUnwrap(try signup())
    server.on("auth/signup/cancel", (204, ""))
    try await engine.cancelSignup()
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertNil(try signup())
    XCTAssertNotEqual(installation(), op.installationID)
    XCTAssertEqual(server.calls("auth/signup/cancel").first?.body["completion_id"], op.completionID)
  }

  func testCancelVerification() async throws {
    server.on("auth/email/register", (200, AccountSamples.register))
    server.on("auth/signup/cancel", (204, ""))
    try await engine.register(email: "fern@example.com", password: "correct horse")
    await engine.cancelVerification()
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertEqual(server.calls("auth/signup/cancel").first?.body["pending_signup_token"], "GrAAYyBOIPBqRYvJYcBt")
  }

  // MARK: Logout

  func testLogoutRevokes() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    server.on("auth/logout", (204, ""))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    let before = installation()
    try await engine.logout()
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertNil(try stored())
    XCTAssertEqual(try logouts(), [])
    XCTAssertNotEqual(installation(), before)
    XCTAssertEqual(server.calls("auth/logout").first?.body["refresh_token"], "refresh-1")
    let token = await engine.accessToken()
    XCTAssertNil(token)
  }

  func testOfflineLogoutIsRetriedAtNextLaunch() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    server.on("auth/logout", (-1, ""))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    try await engine.logout()
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertEqual(try logouts(), ["refresh-1"])
    server.on("auth/logout", (204, ""))
    await engine.restore()
    XCTAssertEqual(try logouts(), [])
    XCTAssertEqual(server.calls("auth/logout").count, 2)
    XCTAssertEqual(engine.phase, .guest)
  }

  func testLogoutThatCannotBeQueuedNorSentSaysSo() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    server.on("auth/logout", (-1, ""))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    vault.failWrites = true
    do {
      try await engine.logout()
      XCTFail("logout reported durable")
    } catch {
      XCTAssertEqual(error as? AccountError, .logoutNotDurable)
    }
    XCTAssertEqual(engine.phase, .guest)
  }

  func testUnstorableSessionIsRevoked() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    server.on("auth/logout", (204, ""))
    _ = try engine.installationID()
    vault.failWrites = true
    do {
      try await engine.signIn(email: "fern@example.com", password: "correct horse")
      XCTFail("signed in without a stored credential")
    } catch {}
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertEqual(server.calls("auth/logout").first?.body["refresh_token"], "refresh-1")
  }

  func testNewSignInRevokesAnEarlierCredential() async throws {
    try storeRefresh("refresh-old")
    server.on("auth/refresh", (503, ""))
    await engine.restore()
    XCTAssertEqual(engine.phase, .unavailable)
    server.on("auth/email/login", (200, AccountSamples.session()))
    server.on("auth/logout", (204, ""))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    XCTAssertEqual(try stored()?.token, "refresh-1")
    for _ in 0..<5 { await Task.yield() }
    XCTAssertEqual(server.calls("auth/logout").first?.body["refresh_token"], "refresh-old")
  }

  // MARK: Member calls

  func testUnauthorizedCallRenewsOnce() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("me", (401, AccountSamples.error("auth_required")), (200, AccountSamples.me))
    server.on("auth/refresh", (200, AccountSamples.session(access: "access-2", refresh: "refresh-2")))
    let me = try await engine.me()
    XCTAssertEqual(me.nickname, "Fern_42")
    XCTAssertEqual(server.calls("me").map(\.bearer), ["Bearer access-1", "Bearer access-2"])
  }

  func testWrongReauthPasswordKeepsTheSession() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("auth/email/reauth", (401, AccountSamples.error("reauth_required")))
    do {
      _ = try await engine.reauthenticate(password: "wrong")
      XCTFail("reauthenticated")
    } catch {
      XCTAssertEqual(AccountMessage.of(AccountError.from(error), action: .reauth), .reauthPassword)
    }
    XCTAssertNotNil(engine.phase.member)
    XCTAssertTrue(server.calls("auth/refresh").isEmpty)
  }

  func testRevokedSessionEndsAfterTheSecondRejection() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("entitlements", (401, AccountSamples.error("session_revoked")))
    server.on("auth/refresh", (401, AccountSamples.error("session_revoked")))
    do {
      _ = try await engine.entitlements()
      XCTFail("loaded")
    } catch {}
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertNil(try stored())
  }

  func testNicknameChangeTakesTheNewToken() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("me/nickname", (200, AccountSamples.nickname))
    try await engine.changeNickname("Fern_43")
    XCTAssertEqual(engine.phase.member?.nickname, "Fern_43")
    let token = await engine.accessToken()
    XCTAssertEqual(token, "access-nick")
    XCTAssertEqual(server.calls("me/nickname").first?.method, "PATCH")
  }

  func testDeleteAccount() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("auth/email/reauth", (200, AccountSamples.reauth))
    server.on("me", (202, AccountSamples.deletion))
    let proof = try await engine.reauthenticate(password: "correct horse")
    try await engine.deleteAccount(reauth: proof)
    XCTAssertEqual(engine.phase, .guest)
    XCTAssertNil(try stored())
    let delete = try XCTUnwrap(server.calls("me").first)
    XCTAssertEqual(delete.method, "DELETE")
    XCTAssertEqual(delete.body["reauth_token"], "7SyiJPb9_WI9-7aAQkfG")
  }

  func testDevicesAndEntitlements() async throws {
    server.on("auth/email/login", (200, AccountSamples.session()))
    try await engine.signIn(email: "fern@example.com", password: "correct horse")
    server.on("auth/sessions", (200, AccountSamples.sessions))
    server.on("entitlements", (200, AccountSamples.entitlements))
    server.on("auth/sessions/ed9c7046-d523-4127-ba01-8f744105dbf5", (204, ""))
    let devices = try await engine.devices()
    XCTAssertEqual(devices.count, 2)
    try await engine.revokeDevice(devices[0].session_id)
    XCTAssertEqual(server.calls("auth/sessions/ed9c7046-d523-4127-ba01-8f744105dbf5").first?.method, "DELETE")
    let entitlements = try await engine.entitlements()
    XCTAssertEqual(entitlements.tier, .plus)
  }

  func testLockRunsInOrder() async {
    let lock = AccountLock()
    final class Log { var items = [Int]() }
    let log = Log()
    async let first: Void = lock.run {
      log.items.append(1)
      await Task.yield()
      await Task.yield()
      log.items.append(2)
    }
    async let second: Void = lock.run {
      log.items.append(3)
    }
    _ = await (first, second)
    XCTAssertTrue(log.items == [1, 2, 3] || log.items == [3, 1, 2], "\(log.items)")
  }
}
