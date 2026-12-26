import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Secret storage of the account: the Keychain in the app, memory in tests.
/// `write(item, nil)` deletes. Both throw when the store refuses.
protocol AccountVault: AnyObject {
  func read(_ item: AccountVaultItem) throws -> Data?
  func write(_ item: AccountVaultItem, _ data: Data?) throws
}

enum AccountVaultItem: String, CaseIterable {
  /// `StoredRefresh` as JSON.
  case refresh
  /// The pseudonymous installation id, a random UUID string.
  case installation
  /// `SignupOperation` as JSON.
  case signup
  /// Refresh tokens whose server revocation is still owed, as a JSON array.
  case logouts
}

final class MemoryVault: AccountVault {
  var items = [AccountVaultItem: Data]()
  var failWrites = false
  func read(_ item: AccountVaultItem) throws -> Data? { items[item] }
  func write(_ item: AccountVaultItem, _ data: Data?) throws {
    if failWrites { throw AccountError.storage }
    items[item] = data
  }
}

/// Serialises the operations that read or replace credentials, so a slow restore or refresh
/// can never finish after a logout or a new sign-in and bring old state back.
@MainActor
final class AccountLock {
  private var busy = false
  private var waiting = [CheckedContinuation<Void, Never>]()

  func run<T>(_ body: () async throws -> T) async rethrows -> T {
    if busy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      busy = true
    }
    defer {
      if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
    return try await body()
  }
}

/// The account session: sign-in, two-phase signup, refresh rotation, logout with a retried
/// revocation, and the member's calls. Pure Foundation, so every rule runs in unit tests;
/// `Session` in the app wraps it for SwiftUI.
@MainActor
final class AccountEngine {
  typealias Transport = (URLRequest) async throws -> (Int, Data)

  private(set) var phase = AccountPhase.restoring {
    didSet { if phase != oldValue { onChange?(phase) } }
  }
  var onChange: ((AccountPhase) -> Void)?

  private let transport: Transport
  private let vault: AccountVault
  private let clock: () -> Date
  private let lock = AccountLock()
  private var access: AccessToken?

  init(vault: AccountVault, clock: @escaping () -> Date = Date.init, transport: @escaping Transport) {
    self.vault = vault
    self.clock = clock
    self.transport = transport
  }

  static func urlSession(_ request: URLRequest) async throws -> (Int, Data) {
    let (data, response) = try await URLSession.shared.data(for: request)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
  }

  private func apply(_ event: AccountEvent) { phase = AccountReducer.reduce(phase, event) }

  // MARK: Restore

  /// Run at launch: owed revocations first, then a pending signup, then the stored
  /// credential is refreshed.
  func restore() async {
    _ = await drainLogouts()
    await lock.run {
      apply(.restoring)
      let op: SignupOperation?
      do {
        op = try load(.signup)
      } catch {
        abandonLocally()
        return
      }
      if let op {
        apply(.pendingSignup(nickname: op.nickname))
        guard op.nickname != nil else { return }
        do {
          try await finish(op)
        } catch {
          try? await signupFailed(error, op)
        }
        return
      }
      _ = await refreshLocked()
    }
  }

  /// A fresh install of the app. The Keychain keeps items across a reinstall, but a new
  /// install starts as a guest, as on Android: a credential left by the earlier install is
  /// queued for revocation (sent by the next `restore`), never restored.
  func forgetEarlierInstall() async {
    await lock.run {
      if let stored: StoredRefresh = try? load(.refresh) {
        try? enqueueLogout(stored.token)
        try? vault.write(.refresh, nil)
      }
      if let op: SignupOperation = try? load(.signup) {
        _ = try? await send(AccountAPI.cancelSignup(op))
        try? vault.write(.signup, nil)
      }
      access = nil
      try? rotateInstallation()
    }
  }

  // MARK: Sign-in

  func signIn(email: String, password: String) async throws {
    try await begin { AccountAPI.login(email: email, password: password, installation: $0) }
  }

  func exchangeYandex(_ providerToken: String) async throws {
    try await begin { AccountAPI.yandexExchange(providerToken: providerToken, installation: $0) }
  }

  /// Sends the registration; the account service mails a code.
  func register(email: String, password: String) async throws {
    try await lock.run {
      let installation = try prepareNewAuthentication()
      let answer: AuthAnswer = try await decode(
        AccountAPI.register(email: email, password: password, installation: installation))
      guard case .verificationRequired(let pending) = answer.outcome else {
        throw AccountError.invalid
      }
      apply(
        .verificationSent(
          VerificationStep(
            email: email.trimmingCharacters(in: .whitespaces), pendingToken: pending.token,
            expiresIn: pending.expiresIn, installationID: installation)))
    }
  }

  func verify(code: String) async throws {
    guard case .verification(let step) = phase else { throw AccountError.signedOut }
    try await lock.run {
      let answer: AuthAnswer = try await decode(
        AccountAPI.verify(
          pending: step.pendingToken, code: code, installation: step.installationID))
      try await accept(answer, installation: step.installationID)
    }
  }

  /// Leaves the code step. The pending registration is cancelled on the server when it can
  /// be; it also expires on its own.
  func cancelVerification() async {
    guard case .verification(let step) = phase else { return }
    await lock.run {
      apply(.signedOut)
      let op = SignupOperation(
        provider: "email", pendingToken: step.pendingToken, completionID: UUID().uuidString,
        installationID: step.installationID, expiresIn: step.expiresIn)
      _ = try? await send(AccountAPI.cancelSignup(op))
    }
  }

  /// The code's lifetime and the token the confirm must send back with it.
  func requestPasswordReset(email: String) async throws -> (expiresIn: Int, token: String?) {
    let answer: PasswordResetAnswer = try await decode(AccountAPI.resetRequest(email: email))
    return (answer.expires_in ?? 900, answer.reset_token)
  }

  func confirmPasswordReset(email: String, code: String, newPassword: String, token: String?)
    async throws
  {
    try await send(
      AccountAPI.resetConfirm(email: email, code: code, newPassword: newPassword, token: token))
  }

  private func begin(_ request: (String) -> URLRequest) async throws {
    try await lock.run {
      let installation = try prepareNewAuthentication()
      let answer: AuthAnswer = try await decode(request(installation))
      try await accept(answer, installation: installation)
    }
  }

  /// Must run under the lock.
  private func accept(_ answer: AuthAnswer, installation: String) async throws {
    switch answer.outcome {
    case .session(let session):
      try await acceptSession(session)
    case .profileRequired(let pending):
      let op = SignupOperation(
        provider: pending.provider, pendingToken: pending.token, completionID: UUID().uuidString,
        installationID: installation, expiresIn: pending.expiresIn)
      do {
        try save(.signup, op)
      } catch {
        _ = try? await send(AccountAPI.cancelSignup(op))
        throw AccountError.storage
      }
      apply(.pendingSignup(nickname: nil))
    default:
      throw AccountError.invalid
    }
  }

  /// A credential left from an earlier account is revoked before another one is accepted,
  /// as on Android. Must run under the lock.
  private func prepareNewAuthentication() throws -> String {
    if let stored: StoredRefresh = try? load(.refresh) {
      try? enqueueLogout(stored.token)
      try? vault.write(.refresh, nil)
      access = nil
      try? rotateInstallation()
      let token = stored.token
      Task { [weak self] in _ = await self?.revoke(token) }
    }
    if (try? load(.signup) as SignupOperation?) != nil { throw AccountError.signupInProgress }
    return try installationID()
  }

  // MARK: Two-phase signup

  /// Sends the nickname. A retry after an unclear answer reuses the stored completion id and
  /// the nickname saved with it, whatever the field says now.
  func completeProfile(nickname: String) async throws {
    try await lock.run {
      guard var op: SignupOperation = try load(.signup) else { throw AccountError.signedOut }
      if op.nickname == nil {
        op.nickname = nickname.precomposedStringWithCompatibilityMapping
        try save(.signup, op)
      }
      apply(.pendingSignup(nickname: op.nickname))
      do {
        try await finish(op)
      } catch {
        try await signupFailed(error, op)
      }
    }
  }

  /// "Cancel and stay Guest": rolls the pending account back on the server.
  func cancelSignup() async throws {
    try await lock.run {
      guard let op: SignupOperation = try load(.signup) else {
        apply(.signedOut)
        return
      }
      do {
        try await send(AccountAPI.cancelSignup(op))
      } catch {
        let failure = AccountError.from(error)
        let code = failure.code ?? ""
        if code == "pending_signup_replayed" || code == "signup_completion_cancelled" {
          abandonLocally()
          return
        }
        if code == "signup_completion_conflict" {
          abandonLocally()
          throw failure
        }
        if SignupDecision.ambiguous.contains(code) || code == "signup_already_confirmed" {
          switch await reconcile(op) {
          case .member: throw AccountError.signupAlreadyConfirmed
          case .failed(let error): throw error
          case .noCredential:
            if code == "signup_already_confirmed", op.nickname != nil {
              try await finish(op)
              throw AccountError.signupAlreadyConfirmed
            }
            abandonLocally()
            if code == "signup_already_confirmed" { throw AccountError.signupAlreadyConfirmed }
            return
          }
        }
        throw failure
      }
      abandonLocally()
    }
  }

  /// Complete, store the credential, then confirm: until the credential is stored the
  /// server account stays unusable and can be cancelled. Must run under the lock.
  private func finish(_ operation: SignupOperation) async throws {
    var op = operation
    guard let nickname = op.nickname else { throw AccountError.signupInProgress }
    let answer: AuthAnswer = try await decode(AccountAPI.completeSignup(op, nickname: nickname))
    guard case .session(let session) = answer.outcome else { throw AccountError.invalid }
    try save(.refresh, StoredRefresh(token: session.refreshToken))
    if !op.confirmationAttempted {
      op.confirmationAttempted = true
      try save(.signup, op)
    }
    try await send(AccountAPI.confirmSignup(op))
    do {
      try vault.write(.signup, nil)
    } catch {
      apply(.unavailable)
      throw AccountError.storage
    }
    access = AccessToken(session.accessToken, expiresIn: session.expiresIn, now: clock())
    apply(.signedIn(session.profile))
  }

  /// Must run under the lock. Returns only when the account ended up signed in.
  private func signupFailed(_ error: Error, _ operation: SignupOperation) async throws {
    var op = operation
    let failure = AccountError.from(error)
    switch SignupDecision.of(failure, confirmationAttempted: op.confirmationAttempted) {
    case .reopenNickname:
      op.nickname = nil
      try? save(.signup, op)
      apply(.pendingSignup(nickname: nil))
      throw failure
    case .reconcile:
      switch await reconcile(op) {
      case .member: return
      case .failed(let error):
        apply(.pendingSignup(nickname: op.nickname))
        throw error
      case .noCredential:
        abandonLocally()
        throw op.confirmationAttempted ? AccountError.signupAlreadyConfirmed : failure
      }
    case .abandon:
      abandonLocally()
      throw failure
    case .keep:
      apply(.pendingSignup(nickname: op.nickname))
      throw failure
    }
  }

  private enum Reconciliation { case member, noCredential, failed(AccountError) }

  /// Settles an expired signup without guessing: a refresh with the stored credential proves
  /// a confirmed account, a definitive refusal proves there is none. Must run under the lock.
  private func reconcile(_ op: SignupOperation) async -> Reconciliation {
    guard var stored: StoredRefresh = try? load(.refresh) else { return .noCredential }
    if stored.rotation == nil {
      stored.rotation = UUID().uuidString
      guard (try? save(.refresh, stored)) != nil else { return .failed(.storage) }
    }
    do {
      let answer: AuthAnswer = try await decode(
        AccountAPI.refresh(stored.token, rotation: stored.rotation ?? ""))
      guard case .session(let session) = answer.outcome else { return .failed(.invalid) }
      try save(.refresh, StoredRefresh(token: session.refreshToken))
      try vault.write(.signup, nil)
      access = AccessToken(session.accessToken, expiresIn: session.expiresIn, now: clock())
      apply(.signedIn(session.profile))
      return .member
    } catch {
      let failure = AccountError.from(error)
      return failure.endsSession ? .noCredential : .failed(failure)
    }
  }

  /// Forgets a signup on this phone: new installation id, no credential, no operation.
  private func abandonLocally() {
    access = nil
    let rotated = (try? rotateInstallation()) != nil
    let cleared = (try? vault.write(.refresh, nil)) != nil
    let forgotten = (try? vault.write(.signup, nil)) != nil
    apply(rotated && cleared && forgotten ? .signedOut : .unavailable)
  }

  // MARK: Access token

  /// The access token, renewed first when it is about to expire or when `fresh` asks for it
  /// after a 401. `rejected` names the token the server refused, when the caller knows it.
  /// Concurrent callers share one refresh: whoever waited behind a refresh gets its result.
  /// Nil when there is no member.
  func accessToken(fresh: Bool = false, rejected: String? = nil) async -> String? {
    let now = clock()
    if !fresh, phase.member != nil, let access, access.usable(at: now) { return access.value }
    let observed = access?.value
    return await lock.run {
      switch phase {
      case .member, .unavailable: break
      default: return nil
      }
      let now = clock()
      if let access, access.usable(at: now) {
        if !fresh { return access.value }
        if let rejected {
          if access.value != rejected { return access.value }
        } else if access.value != observed || access.recent(at: now) {
          return access.value
        }
      }
      return try? await refreshLocked().get()
    }
  }

  /// One refresh rotation. Must run under the lock.
  private func refreshLocked() async -> Result<String, AccountError> {
    let stored: StoredRefresh?
    do {
      stored = try load(.refresh)
    } catch {
      access = nil
      apply(.unavailable)
      return .failure(.storage)
    }
    guard var stored else {
      access = nil
      apply(.noCredential)
      return .failure(.signedOut)
    }
    if loggedOut().contains(stored.token) {
      // Its revocation is owed: never turn it back into a session.
      try? vault.write(.refresh, nil)
      access = nil
      apply(.signedOut)
      return .failure(.signedOut)
    }
    if stored.rotation == nil {
      stored.rotation = UUID().uuidString
      do {
        try save(.refresh, stored)
      } catch {
        access = nil
        apply(.unavailable)
        return .failure(.storage)
      }
    }
    do {
      let answer: AuthAnswer = try await decode(
        AccountAPI.refresh(stored.token, rotation: stored.rotation ?? ""))
      guard case .session(let session) = answer.outcome else { throw AccountError.invalid }
      try await acceptSession(session)
      return .success(session.accessToken)
    } catch {
      let failure = AccountError.from(error)
      access = nil
      if failure.endsSession {
        try? vault.write(.refresh, nil)
        try? rotateInstallation()
      }
      apply(.refreshFailed(failure))
      return .failure(failure)
    }
  }

  /// Stores a new credential. When the Keychain refuses, the session the server just made is
  /// revoked (or queued) rather than left alive. Must run under the lock.
  private func acceptSession(_ session: AuthSession) async throws {
    do {
      try save(.refresh, StoredRefresh(token: session.refreshToken))
    } catch {
      let queued = (try? enqueueLogout(session.refreshToken)) != nil
      let revoked = queued ? false : await revoke(session.refreshToken)
      try? vault.write(.refresh, nil)
      try? rotateInstallation()
      access = nil
      apply(.signedOut)
      throw queued || revoked ? AccountError.storage : AccountError.logoutNotDurable
    }
    access = AccessToken(session.accessToken, expiresIn: session.expiresIn, now: clock())
    apply(.signedIn(session.profile))
  }

  // MARK: Logout

  /// Signs out at once on this phone, then revokes on the server. A revocation that cannot
  /// run now stays queued in the Keychain and is retried at the next launch.
  func logout() async throws {
    try await lock.run {
      let stored: StoredRefresh? = try? load(.refresh)
      let queued = stored.map { (try? enqueueLogout($0.token)) != nil } ?? false
      let cleared = (try? vault.write(.refresh, nil)) != nil
      access = nil
      apply(.signedOut)
      try? rotateInstallation()
      guard let stored else { return }
      if await revoke(stored.token) { return }
      if !(queued && cleared) { throw AccountError.logoutNotDurable }
    }
  }

  /// Sends `/auth/logout` once and drops the token from the queue when the server took it.
  @discardableResult
  private func revoke(_ token: String) async -> Bool {
    do {
      try await send(AccountAPI.logout(token))
    } catch {
      // Only a server or network failure is worth a retry; any other refusal means the
      // server holds nothing live for this token.
      if AccountError.from(error).isTransient { return false }
    }
    var queue = loggedOut()
    queue.removeAll { $0 == token }
    try? save(.logouts, queue)
    return true
  }

  /// Retries every owed revocation. True when none is left.
  func drainLogouts() async -> Bool {
    var allDone = true
    for token in loggedOut() where !(await revoke(token)) { allDone = false }
    return allDone
  }

  private func loggedOut() -> [String] { (try? load(.logouts)) ?? [] }

  private func enqueueLogout(_ token: String) throws {
    var queue = loggedOut()
    if !queue.contains(token) { queue.append(token) }
    try save(.logouts, Array(queue.suffix(20)))
  }

  // MARK: Member calls

  /// Runs a member request with the access token. A 401 for the session renews the token
  /// once and repeats the request; a second one ends the session.
  @discardableResult
  func authorized(_ build: (String) -> URLRequest) async throws -> Data {
    guard let token = await accessToken() else {
      throw phase == .unavailable ? AccountError.unavailable : AccountError.signedOut
    }
    do {
      return try await send(build(token))
    } catch let first as AccountError where first.isSessionRejection {
      guard let next = await accessToken(fresh: true, rejected: token), next != token else {
        throw first
      }
      do {
        return try await send(build(next))
      } catch let second as AccountError where second.isSessionRejection {
        await lock.run {
          if access?.value == next {
            access = nil
            try? vault.write(.refresh, nil)
            try? rotateInstallation()
            apply(.signedOut)
          }
        }
        throw second
      }
    }
  }

  func me() async throws -> AccountMe { try decodeData(await authorized(AccountAPI.me)) }

  func devices() async throws -> [AccountDevice] {
    let list: DeviceList = try decodeData(await authorized(AccountAPI.sessions))
    return list.sessions
  }

  func revokeDevice(_ id: String) async throws {
    try await authorized { AccountAPI.revokeSession(id, token: $0) }
  }

  func entitlements() async throws -> Entitlements {
    try decodeData(await authorized(AccountAPI.entitlements))
  }

  /// The answer carries a new access token with the new nickname.
  func changeNickname(_ nickname: String) async throws {
    let answer: NicknameAnswer = try decodeData(
      await authorized { AccountAPI.nickname(nickname, token: $0) })
    await lock.run {
      guard phase.member != nil else { return }
      access = AccessToken(answer.access_token, expiresIn: answer.expires_in ?? 900, now: clock())
      apply(.nicknameChanged(answer.nickname))
    }
  }

  /// A short-lived proof for deletion, from the account password.
  func reauthenticate(password: String) async throws -> String {
    let answer: ReauthAnswer = try decodeData(
      await authorized { AccountAPI.emailReauth(password: password, token: $0) })
    return answer.reauth_token
  }

  /// The same proof from a fresh provider sign-in.
  func reauthenticate(provider: String, providerToken: String) async throws -> String {
    let answer: ReauthAnswer = try decodeData(
      await authorized {
        AccountAPI.providerReauth(provider: provider, providerToken: providerToken, token: $0)
      })
    return answer.reauth_token
  }

  /// Queues the account for deletion, then forgets it on this phone.
  func deleteAccount(reauth: String) async throws {
    try await authorized { AccountAPI.deleteAccount(reauth: reauth, token: $0) }
    await lock.run {
      access = nil
      try? vault.write(.refresh, nil)
      try? rotateInstallation()
      apply(.signedOut)
    }
  }

  // MARK: Plumbing

  @discardableResult
  private func send(_ request: URLRequest) async throws -> Data {
    let status: Int
    let data: Data
    do {
      (status, data) = try await transport(request)
    } catch {
      throw AccountError.network
    }
    if (200..<300).contains(status) { return data }
    throw AccountError.from(status: status, body: data)
  }

  private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
    try decodeData(await send(request))
  }

  private func decodeData<T: Decodable>(_ data: Data) throws -> T {
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw AccountError.invalid
    }
  }

  private func load<T: Decodable>(_ item: AccountVaultItem) throws -> T? {
    guard let data = try vault.read(item) else { return nil }
    return try JSONDecoder().decode(T.self, from: data)
  }

  private func save<T: Encodable>(_ item: AccountVaultItem, _ value: T) throws {
    try vault.write(item, try JSONEncoder().encode(value))
  }

  /// The installation id, created on first use.
  func installationID() throws -> String {
    if let data = try vault.read(.installation), let text = String(data: data, encoding: .utf8),
      UUID(uuidString: text) != nil
    {
      return text
    }
    let fresh = UUID().uuidString.lowercased()
    try vault.write(.installation, Data(fresh.utf8))
    return fresh
  }

  /// A new installation id after a credential ends, so a shared phone does not reuse it.
  private func rotateInstallation() throws {
    try vault.write(.installation, Data(UUID().uuidString.lowercased().utf8))
  }
}
