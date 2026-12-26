import SwiftUI

/// Why a guest is asked to sign in. It picks the headline of the quick sign-in sheet.
enum SignInReason: String, Identifiable {
  case general, post, answer, like, follow, share, doctor, plans
  var id: String { rawValue }
}

/// The account session of this install. One instance lives in `PlantApp` and reaches every
/// screen as an environment object.
///
/// What other screens may rely on:
///  - `member` is nil for a guest and holds the community identity of a signed-in member;
///  - `await requireAccount(reason)` is the gate in front of a member-only action. It
///    returns true at once for a member. For a guest it opens the quick sign-in sheet in
///    place and returns whether the guest signed in. Never show a toast or push the account
///    screen instead;
///  - `tier` is the member's plan (a guest is `.free`). Screens only hide or show with it:
///    the server decides what a plan may do;
///  - a sheet or full-screen cover that offers member-only actions applies `.signInGate()`
///    to its root, so the quick sign-in sheet can open above it;
///  - requests built with `API.request` and sent with `API.send` / `API.fetch` carry the
///    member's token on their own, so screens never handle tokens.
///
/// Inside, `AccountEngine` (PlantCore) does the work: the refresh token, the installation id,
/// a pending signup and owed logout revocations live in the Keychain, the access token only
/// in memory. Under the UI tests (`-UITest`) there is no engine: no network, no Keychain,
/// always a guest.
@MainActor
final class Session: ObservableObject {
  struct Member: Equatable {
    let actorID: String
    var nickname: String
  }

  /// Plans in rising order, as the account service names them.
  enum Tier: String, Comparable {
    case free, plus, pro
    static func < (a: Tier, b: Tier) -> Bool { a.rank < b.rank }
    private var rank: Int { self == .free ? 0 : self == .plus ? 1 : 2 }
  }

  @Published private(set) var member: Member?
  @Published private(set) var tier = Tier.free
  /// Non-nil while the quick sign-in sheet is on screen.
  @Published var prompt: SignInReason?
  var signedIn: Bool { member != nil }
  /// The `signInGate()` hosts on screen, outermost first. The last one presents the sheet.
  @Published var gates = [UUID]()
  /// The full account state, for the sign-in sheet and the profile.
  @Published private(set) var phase = AccountPhase.restoring
  /// The plan and today's quotas, loaded after sign-in and on demand.
  @Published private(set) var entitlements: Entitlements?
  /// The member's community profile photo, nil when there is none.
  @Published private(set) var avatarURL: URL?
  private var authorToken: String?
  /// The user accepted the account disclosure in its current version.
  @Published private(set) var disclosureAccepted: Bool
  let demo: Bool
  private let engine: AccountEngine?
  private var waiting = [CheckedContinuation<Bool, Never>]()

  /// The same version string as Android's `AccountDisclosurePrefs`: a new version of the
  /// disclosure or the community rules asks again.
  static let disclosureVersion = "account-identity-v2-community-rules"
  private static let disclosureKey = "accountDisclosureVersion"
  private static let installedKey = "accountInstallMarker"

  init() {
    #if DEBUG
      demo = ProcessInfo.processInfo.arguments.contains("-UITest")
    #else
      demo = false
    #endif
    disclosureAccepted =
      !demo
      && UserDefaults.standard.string(forKey: Session.disclosureKey) == Session.disclosureVersion
    if demo {
      engine = nil
      phase = .guest
    } else {
      engine = AccountEngine(vault: KeychainVault(), transport: AccountEngine.urlSession)
    }
    API.token = { [weak self] fresh in await self?.accessToken(fresh: fresh) }
    ProfileTheme.start()
    guard let engine else { return }
    engine.onChange = { [weak self] phase in self?.update(phase) }
    Task { await self.start() }
  }

  private func start() async {
    guard let engine else { return }
    if !UserDefaults.standard.bool(forKey: Session.installedKey) {
      await engine.forgetEarlierInstall()
      UserDefaults.standard.set(true, forKey: Session.installedKey)
    }
    await engine.restore()
  }

  private func update(_ phase: AccountPhase) {
    let wasMember = member != nil
    self.phase = phase
    member = phase.member.map { Member(actorID: $0.community_actor_id, nickname: $0.nickname) }
    if member == nil {
      entitlements = nil
      tier = .free
      avatarURL = nil
      authorToken = nil
    } else if !wasMember {
      Task {
        await loadEntitlements()
        await loadAvatar()
      }
    }
  }

  func requireAccount(_ reason: SignInReason = .general) async -> Bool {
    if signedIn { return true }
    if phase == .unavailable || phase == .restoring {
      // Waits for a restore in progress, or tries once more to reach the account service.
      _ = await engine?.accessToken(fresh: true)
      if signedIn { return true }
    }
    prompt = reason
    return await withCheckedContinuation { waiting.append($0) }
  }

  /// The sheet calls this when it closes, whatever the outcome.
  func promptClosed() {
    prompt = nil
    let done = signedIn
    waiting.forEach { $0.resume(returning: done) }
    waiting = []
  }

  /// The access token for the app API, renewed first when `fresh` is set. Nil for a guest.
  func accessToken(fresh: Bool) async -> String? {
    await engine?.accessToken(fresh: fresh)
  }

  // MARK: What the sheet and the profile call

  private func core() throws -> AccountEngine {
    guard let engine else { throw AccountError.unavailable }
    return engine
  }

  func acceptDisclosure() {
    if !demo { UserDefaults.standard.set(Session.disclosureVersion, forKey: Session.disclosureKey) }
    disclosureAccepted = true
  }

  /// Tries the stored credential again after the service was unreachable.
  func retry() async {
    guard let engine else { return }
    _ = await engine.drainLogouts()
    _ = await engine.accessToken(fresh: true)
  }

  func signIn(email: String, password: String) async throws {
    try await core().signIn(email: email, password: password)
  }

  func register(email: String, password: String) async throws {
    try await core().register(email: email, password: password)
  }

  func verify(code: String) async throws { try await core().verify(code: code) }

  func cancelVerification() async { await engine?.cancelVerification() }

  func requestPasswordReset(email: String) async throws -> (expiresIn: Int, token: String?) {
    try await core().requestPasswordReset(email: email)
  }

  func confirmPasswordReset(email: String, code: String, newPassword: String, token: String?)
    async throws
  {
    try await core().confirmPasswordReset(
      email: email, code: code, newPassword: newPassword, token: token)
  }

  func completeProfile(nickname: String) async throws {
    try await core().completeProfile(nickname: nickname)
  }

  func cancelSignup() async throws { try await core().cancelSignup() }

  func logout() async throws { try await core().logout() }

  func me() async throws -> AccountMe { try await core().me() }

  func devices() async throws -> [AccountDevice] { try await core().devices() }

  func revokeDevice(_ id: String) async throws { try await core().revokeDevice(id) }

  func changeNickname(_ nickname: String) async throws {
    try await core().changeNickname(nickname)
  }

  func reauthenticate(password: String) async throws -> String {
    try await core().reauthenticate(password: password)
  }

  func deleteAccount(reauth: String) async throws {
    try await core().deleteAccount(reauth: reauth)
  }

  /// Loads the plan and today's quotas. Failures keep the last known values.
  @discardableResult func loadEntitlements() async -> Bool {
    guard let engine, signedIn, let loaded = try? await engine.entitlements() else { return false }
    entitlements = loaded
    tier = Tier(rawValue: loaded.tier.rawValue) ?? .free
    return true
  }

  // MARK: Community profile photo (app API; `API.send` adds the token)

  func loadAvatar() async {
    guard engine != nil, signedIn,
      let me: CommunitySelf = try? await API.fetch(CommunityProfileAPI.me())
    else { return }
    authorToken = me.author_token
    avatarURL = me.author_token.flatMap { author in
      me.avatar_version.flatMap { CommunityProfileAPI.avatarURL(author: author, version: $0) }
    }
  }

  /// Publishes a JPEG the caller has already re-encoded without metadata.
  func uploadAvatar(_ jpeg: Data) async throws {
    guard engine != nil, signedIn else { throw AccountError.signedOut }
    let answer: AvatarUpload = try await API.fetch(CommunityProfileAPI.uploadAvatar(jpeg))
    if let author = answer.author_token ?? authorToken {
      authorToken = author
      avatarURL = CommunityProfileAPI.avatarURL(author: author, version: answer.avatar_version)
    }
  }

  func removeAvatar() async throws {
    guard engine != nil, signedIn else { throw AccountError.signedOut }
    try await API.send(CommunityProfileAPI.deleteAvatar())
    avatarURL = nil
  }

  func signInWithYandex() async throws {
    #if DEBUG
    let token = try await YandexWebSignIn.token()
    try await core().exchangeYandex(token)
    #else
    throw AccountError.unavailable
    #endif
  }

  func reauthenticateWithYandex() async throws -> String {
    let token = try await YandexWebSignIn.token()
    return try await core().reauthenticate(provider: "yandex", providerToken: token)
  }
}

/// Hosts the quick sign-in sheet and the limit dialog. The app root has one; every sheet
/// whose content can ask for an account or spend an allowance adds its own, because a
/// covered screen cannot present. Only the last one on screen presents.
struct SignInGate: ViewModifier {
  @EnvironmentObject var session: Session
  @ObservedObject private var limits = LimitCenter.shared
  @State private var id = UUID()
  func body(content: Content) -> some View {
    content
      .onAppear { session.gates.append(id) }
      .onDisappear { session.gates.removeAll { $0 == id } }
      .sheet(
        item: Binding(
          get: { session.gates.last == id ? session.prompt : nil },
          set: { if $0 == nil { session.prompt = nil } }),
        onDismiss: { session.promptClosed() }
      ) { reason in
        QuickSignIn(reason: reason)
      }
      .sheet(
        item: Binding(
          get: { session.gates.last == id && session.prompt == nil ? limits.dialog : nil },
          set: { if $0 == nil { limits.dialog = nil } }),
        onDismiss: {
          guard limits.signInAfter else { return }
          limits.signInAfter = false
          Task { _ = await session.requireAccount(.general) }
        }
      ) { dialog in
        LimitDialogSheet(dialog: dialog)
      }
  }
}

extension View {
  func signInGate() -> some View { modifier(SignInGate()) }
}
