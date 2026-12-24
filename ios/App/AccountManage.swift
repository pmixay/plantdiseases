import PhotosUI
import SwiftUI

/// The account screen (Android `AccountActivity` and `activity_account.xml`) for every state
/// of the account: the avatar, the state or the nickname and the sign-in provider; for a
/// guest the pitch and the two sign-in buttons; the nickname of a new account; for a member
/// the profile card (nickname), the linked sign-in methods, the devices, Log out and Delete
/// account.
struct AccountManageView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @State private var me: AccountMe?
  @State private var devices = [AccountDevice]()
  @State private var signIn = AccountSignInFlow()
  @State private var email = false
  @State private var retrying = false

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        hero
        content
      }
      .padding(.horizontal, Space.gutter).padding(.top, Space.lg).padding(.bottom, Space.xl3)
      .animation(.default, value: session.phase)
    }
    .scrollDismissesKeyboard(.interactively)
    .pageBackground()
    .pageTitle(s.r("account_title"))
    .navigationDestination(isPresented: $email) { EmailAuthView() }
    .accountDisclosure($signIn) { next in
      switch next {
      case .email: email = true
      case .yandex: signIn.yandex(session: session, store: s)
      }
    }
    .task(id: session.signedIn) { await load() }
    .refreshable { await load() }
  }

  // MARK: Hero

  private var hero: some View {
    VStack(spacing: Space.md) {
      if session.signedIn {
        AccountAvatarPicker(size: 112)
      } else {
        Avatar(size: 112)
      }
      Text(state).appFont(size: 28, weight: .black).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("accountState")
      if let provider {
        Text(provider).appFont(size: TextSize.titleSmall).foregroundStyle(ink)
          .multilineTextAlignment(.center)
      }
      if !session.signedIn, session.phase != .restoring {
        Text(s.r("account_login_pitch")).appFont(size: TextSize.titleSmall).foregroundStyle(ink)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var state: String {
    switch session.phase {
    case .member(let profile): return profile.nickname
    case .restoring: return s.r("account_restoring")
    case .unavailable: return s.r("account_temporarily_unavailable")
    case .profileRequired: return s.r("account_finish_profile")
    case .guest, .verification: return s.r("account_login_title")
    }
  }

  /// "Yandex ID: Name", the provider and the name it gave.
  private var provider: String? {
    guard session.signedIn, let primary = me?.primary_provider else { return nil }
    let label = AccountProviderName.of(primary.provider, s)
    guard let name = primary.display_name, !name.isEmpty else { return label }
    return s.r("account_provider_name", label, name)
  }

  // MARK: Content per state

  @ViewBuilder private var content: some View {
    switch session.phase {
    case .restoring:
      ProgressView().tint(tone("primary")).padding(.top, Space.xl)
    case .profileRequired(let frozen):
      AccountNicknameCard(frozen: frozen).padding(.top, Space.xl)
    case .member:
      AccountMemberCards(me: me, devices: devices) { await load() }
        .padding(.top, Space.xl)
    case .unavailable:
      Button {
        retrying = true
        Task {
          await session.retry()
          retrying = false
        }
      } label: {
        Text(s.r("account_retry"))
      }
      .appButton(.outlined, fullWidth: true)
      .disabled(retrying)
      .padding(.top, Space.xl)
      .accessibilityIdentifier("accountRetry")
      guestCard
    case .guest, .verification:
      guestCard
    }
  }

  private var guestCard: some View {
    VStack(spacing: Space.md) {
      if let problem = signIn.problem {
        Text(problem).appFont(size: TextSize.body, weight: .bold)
          .foregroundStyle(tone("disease_red"))
          .multilineTextAlignment(.center)
      }
      if signIn.busy {
        ProgressView().progressViewStyle(.linear).tint(tone("primary"))
      }
      AccountProviderButtons(
        busy: signIn.busy,
        yandex: { signIn.begin(.yandex, session: session) },
        email: { signIn.begin(.email, session: session) }
      )
    }
    .surfaceCard()
    .padding(.top, Space.xl)
  }

  private func load() async {
    guard session.signedIn, !session.demo else {
      me = nil
      devices = []
      return
    }
    do {
      async let profile = session.me()
      async let list = session.devices()
      me = try await profile
      devices = try await list.sorted { $0.current && !$1.current }
    } catch {
      s.message = s.text(AccountMessage.of(AccountError.from(error)))
    }
    await session.loadEntitlements()
  }
}

/// The member's cards: profile, linked sign-in methods, devices, then Log out and Delete
/// account.
private struct AccountMemberCards: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let me: AccountMe?
  let devices: [AccountDevice]
  let reload: () async -> Void
  @State private var asking = false
  @State private var choosing = false
  @State private var password = false
  @State private var deletionProof: String?
  @State private var busy = false

  var body: some View {
    VStack(spacing: Space.md) {
      AccountNicknameEditor(me: me, reload: reload)
      if let me, !me.providers.isEmpty {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(s.r("account_linked_accounts")).appFont(.title).foregroundStyle(ink)
          Text(me.providers.map { AccountProviderName.of($0, s) }.joined(separator: ", "))
            .appFont(.body).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard()
      }
      if !devices.isEmpty {
        AccountDevicesCard(devices: devices, reload: reload)
      }
      if busy {
        ProgressView().progressViewStyle(.linear).tint(tone("primary"))
      }
      Button(action: logout) {
        ButtonLabel(s.r("account_logout"), icon: "ic_logout")
      }
      .appButton(.dangerOutlined, fullWidth: true)
      .padding(.top, Space.sm)
      .accessibilityIdentifier("accountLogout")
      Button {
        asking = true
      } label: {
        ButtonLabel(s.r("account_delete"), icon: "ic_delete")
      }
      .appButton(.dangerFilled, fullWidth: true)
      .accessibilityIdentifier("accountDelete")
    }
    .disabled(busy)
    .alert(s.r("account_delete"), isPresented: $asking) {
      Button(s.r("cancel"), role: .cancel) {}
      Button(s.r("account_delete_confirm"), role: .destructive) { chooseProof() }
    } message: {
      Text(s.r("account_delete_warning"))
    }
    .confirmationDialog(s.r("account_choose_reauth_provider"), isPresented: $choosing, titleVisibility: .visible) {
      ForEach(proofs, id: \.self) { provider in
        Button(AccountProviderName.of(provider, s)) { prove(provider) }
      }
      Button(s.r("cancel"), role: .cancel) {}
    }
    .sheet(isPresented: $password, onDismiss: {
      if let proof = deletionProof {
        deletionProof = nil
        delete(proof)
      }
    }) {
      AccountPasswordProof { proof in deletionProof = proof }
    }
  }

  /// The linked methods this phone can confirm: email with the password, Yandex ID in the
  /// web sheet. VK ID needs the Android app.
  private var proofs: [String] {
    (me?.providers ?? []).filter { $0 == "email" || $0 == "yandex" }
  }

  private func chooseProof() {
    guard me != nil else {
      s.message = s.r("account_temporarily_unavailable")
      Task { await reload() }
      return
    }
    switch proofs.count {
    case 0:
      s.message = s.t(
        "This account signs in with VK ID, which this app cannot confirm. Delete it from the Android app, or add an email sign-in there first.",
        "Этот аккаунт входит через VK ID, а это приложение не может его подтвердить. Удалите аккаунт в приложении для Android или сначала добавьте там вход по почте."
      )
    case 1: prove(proofs[0])
    default: choosing = true
    }
  }

  private func prove(_ provider: String) {
    if provider == "email" {
      password = true
      return
    }
    busy = true
    Task {
      do {
        let proof = try await session.reauthenticateWithYandex()
        try await session.deleteAccount(reauth: proof)
      } catch {
        s.message = s.text(AccountMessage.of(AccountError.from(error), action: .reauth))
      }
      busy = false
    }
  }

  private func delete(_ proof: String) {
    busy = true
    Task {
      do {
        try await session.deleteAccount(reauth: proof)
      } catch {
        s.message = s.text(AccountMessage.of(AccountError.from(error), action: .reauth))
      }
      busy = false
    }
  }

  private func logout() {
    busy = true
    Task {
      do {
        try await session.logout()
      } catch {
        s.message = s.text(AccountMessage.of(AccountError.from(error)))
      }
      busy = false
    }
  }
}

/// `dialog_account_email_reauth.xml`: the password once more, sent only for the deletion
/// proof. It hands the proof on and closes.
private struct AccountPasswordProof: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  let proved: (String) -> Void
  @State private var password = ""
  @State private var error: String?
  @State private var busy = false

  var body: some View {
    FormSheet(
      s.r("account_email_reauth_title"), message: s.r("account_email_reauth_body"),
      confirm: s.r("account_email_reauth_confirm"), confirmEnabled: !busy,
      cancel: { dismiss() }, done: confirm
    ) {
      AccountOutlinedField(
        label: s.r("account_password"), text: $password, error: error, secure: true,
        content: .password, limit: 128, surface: tone("background")
      )
      .submitLabel(.done)
      .onSubmit(confirm)
      if busy { ProgressView().progressViewStyle(.linear).tint(tone("primary")) }
    }
  }

  private func confirm() {
    guard !busy else { return }
    let typed = password
    if typed.isEmpty || typed.count > 128 {
      error = s.text(.passwordInvalid)
      return
    }
    error = nil
    busy = true
    Task {
      do {
        let proof = try await session.reauthenticate(password: typed)
        password = ""
        proved(proof)
        dismiss()
      } catch {
        self.error = s.text(AccountMessage.of(AccountError.from(error), action: .reauth))
      }
      busy = false
    }
  }
}

/// The profile card: the public nickname, changeable once every 30 days, and Save nickname.
private struct AccountNicknameEditor: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let me: AccountMe?
  let reload: () async -> Void
  @State private var nickname = ""
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("account_profile_section")).appFont(.title).foregroundStyle(ink)
      AccountOutlinedField(
        label: s.r("account_nickname"), text: $nickname, error: error, helper: helper,
        content: .nickname, limit: 24, identifier: "accountNickname"
      )
      .disabled(locked != nil || busy)
      .submitLabel(.done)
      .onSubmit(save)
      .padding(.top, Space.md)
      Button(action: save) {
        ButtonLabel(s.r("account_save_nickname"), icon: "ic_note_pencil")
      }
      .appButton(.filled, fullWidth: true)
      .disabled(busy || locked != nil || trimmed == session.member?.nickname || trimmed.isEmpty)
      .padding(.top, Space.md)
    }
    .surfaceCard()
    .onAppear { if nickname.isEmpty { nickname = session.member?.nickname ?? "" } }
    .onChange(of: session.member?.nickname) { _, value in nickname = value ?? nickname }
  }

  private var trimmed: String { nickname.trimmingCharacters(in: .whitespaces) }
  private var locked: Date? { me?.nicknameLockedUntil(now: Date()) }

  private var helper: String {
    guard let locked else { return s.r("account_nickname_every_30_days") }
    let date = locked.formatted(date: .abbreviated, time: .omitted)
    return s.r("account_nickname_available_on", date)
  }

  private func save() {
    guard !busy, locked == nil else { return }
    if let issue = AccountPolicy.nicknameIssue(trimmed) {
      error = s.text(issue)
      return
    }
    error = nil
    busy = true
    Task {
      do {
        try await session.changeNickname(trimmed)
        await reload()
      } catch {
        self.error = s.text(AccountMessage.of(AccountError.from(error), action: .nickname))
      }
      busy = false
    }
  }
}

/// The devices card: every signed-in device, this one first, each other with a round
/// sign-out button (`item_account_device.xml`).
private struct AccountDevicesCard: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let devices: [AccountDevice]
  let reload: () async -> Void
  @State private var busy: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.r("account_devices")).appFont(.title).foregroundStyle(ink)
      ForEach(devices) { device in
        HStack(spacing: Space.md) {
          IconBadge(icon: "ic_phone", size: 40, iconSize: 22, tint: tone("primary_dark"))
          VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title(device)).appFont(.bodyMedium).foregroundStyle(ink)
            Text(lastActive(device)).appFont(.bodySmall).foregroundStyle(ink)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          if !device.current {
            Button {
              revoke(device)
            } label: {
              Icon("ic_logout", size: 22, tinted: true).foregroundStyle(tone("disease_red"))
                .frame(width: 48, height: 48)
                .overlay(Circle().strokeBorder(tone("disease_red"), lineWidth: Stroke.hairline))
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(busy != nil)
            .accessibilityLabel(Text(s.r("account_sign_out_device")))
          }
        }
        .frame(minHeight: 64)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .surfaceCard()
  }

  private func title(_ device: AccountDevice) -> String {
    if device.current { return s.r("account_device_current") }
    let label = device.device_label ?? ""
    if label.isEmpty || label == "Android device" {
      return s.t("Other device", "Другое устройство")
    }
    return label
  }

  private func lastActive(_ device: AccountDevice) -> String {
    if device.current { return s.r("account_device_active_now") }
    guard let date = device.lastUsed else { return s.r("account_session_time_unknown") }
    return s.r("account_device_last_active", date.formatted(date: .abbreviated, time: .shortened))
  }

  private func revoke(_ device: AccountDevice) {
    busy = device.session_id
    Task {
      do {
        try await session.revokeDevice(device.session_id)
      } catch {
        s.message = s.text(AccountMessage.of(AccountError.from(error)))
      }
      await reload()
      busy = nil
    }
  }
}

/// A sign-in provider's name (`account_provider_*`).
enum AccountProviderName {
  @MainActor
  static func of(_ provider: String, _ s: Store) -> String {
    switch provider {
    case "yandex": return s.r("account_provider_yandex")
    case "vk": return s.r("account_provider_vk")
    case "email": return s.r("account_provider_email")
    default: return s.r("account_provider_unknown")
    }
  }
}

/// The member's round avatar; a tap chooses a new photo, which is re-encoded on the phone
/// (no location or other metadata) before it is sent. A long press offers its removal.
struct AccountAvatarPicker: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let size: CGFloat
  @State private var item: PhotosPickerItem?
  @State private var confirmUpload = false
  @State private var busy = false

  var body: some View {
    // Read here: the picker builds its label outside the main actor.
    let picture = session.avatarURL
    PhotosPicker(selection: $item, matching: .images) {
      ZStack {
        Avatar(url: picture, size: size)
        if busy { ProgressView().tint(tone("primary")) }
      }
    }
    .buttonStyle(.plain)
    .disabled(busy)
    .accessibilityLabel(Text(s.r("account_change_avatar")))
    .accessibilityIdentifier("accountAvatar")
    .contextMenu {
      if session.avatarURL != nil {
        Button(role: .destructive) {
          remove()
        } label: {
          Text(s.t("Remove picture", "Удалить фото"))
        }
      }
    }
    .onChange(of: item) { _, picked in
      if picked != nil { confirmUpload = true }
    }
    .alert(s.r("account_change_avatar"), isPresented: $confirmUpload) {
      Button(s.r("cancel"), role: .cancel) { item = nil }
      Button(s.t("Publish", "Опубликовать")) {
        if let item { upload(item) }
      }
    } message: {
      Text(s.t("Your profile picture will be visible to everyone in Community.",
        "Фото профиля увидят все читатели сообщества."))
    }
  }

  private func upload(_ picked: PhotosPickerItem) {
    busy = true
    Task {
      defer {
        busy = false
        item = nil
      }
      do {
        guard let data = try await picked.loadTransferable(type: Data.self),
          let jpeg = AccountAvatarImage.prepare(data)
        else { throw APIError.invalid }
        try await session.uploadAvatar(jpeg)
      } catch APIError.server(let status, _) where status == 400 || status == 413 || status == 415 {
        s.message = s.r("account_avatar_update_failed")
      } catch APIError.invalid {
        s.message = s.r("account_avatar_update_failed")
      } catch {
        s.report(error)
      }
    }
  }

  private func remove() {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await session.removeAvatar()
      } catch {
        s.report(error)
      }
    }
  }
}

enum AccountAvatarImage {
  /// Redraws the photo (orientation applied, every metadata field dropped) at most 1024
  /// pixels on a side, as a JPEG.
  static func prepare(_ data: Data) -> Data? {
    guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
      return nil
    }
    let scale = min(1, 1024 / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    format.opaque = true
    let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: size))
    }
    return drawn.jpegData(compressionQuality: 0.85)
  }
}
