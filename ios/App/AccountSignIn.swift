import SwiftUI

/// The sheet a guest sees in place when an action needs an account (Android
/// `ui/account/QuickSignIn` and `sheet_quick_sign_in.xml`): the profile icon, why an account
/// helps, Yandex ID and email sign-in, and the nickname of a new account. The account
/// disclosure comes first, once per version. It closes itself once the user is a member, and
/// the waiting `requireAccount` callers continue.
struct QuickSignIn: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  let reason: SignInReason
  @State private var email = false
  @State private var signIn = AccountSignInFlow()

  var body: some View {
    NavigationStack {
      root
        .pageBackground()
        .navigationDestination(isPresented: $email) { EmailAuthView() }
    }
    .accountDisclosure($signIn) { next in
      switch next {
      case .email: email = true
      case .yandex: signIn.yandex(session: session, store: s)
      }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
    .onChange(of: session.member) { _, member in
      guard let member else { return }
      s.message = s.r("quick_sign_in_done", member.nickname)
      dismiss()
    }
  }

  @ViewBuilder private var root: some View {
    if case .verification = session.phase, !email {
      // A registration waiting for its code, left open earlier: the code step in place.
      EmailAuthView(closesWhenDone: false)
    } else {
      ScrollView {
        content
          .padding(.horizontal, Space.xl2).padding(.top, Space.xl2).padding(.bottom, Space.xl3)
          .animation(.default, value: session.phase)
      }
      .scrollDismissesKeyboard(.interactively)
      .toolbar(.hidden, for: .navigationBar)
    }
  }

  @ViewBuilder private var content: some View {
    if case .profileRequired(let frozen) = session.phase {
      AccountNicknameCard(frozen: frozen, framed: false) { dismiss() }
    } else {
      start
    }
  }

  private var start: some View {
    VStack(spacing: 0) {
      ZStack {
        Circle().fill(tone("icon_bg"))
        Icon("ic_profile", size: 36, tinted: true).foregroundStyle(tone("primary"))
      }
      .frame(width: 72, height: 72)
      Text(s.r("quick_sign_in_title")).appFont(.titleLarge).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .padding(.top, Space.lg)
        .accessibilityIdentifier("quickSignInTitle")
      VStack(alignment: .leading, spacing: Space.md) {
        AccountBenefit(icon: "ic_heart", text: s.r("quick_sign_in_benefit_like"))
        AccountBenefit(icon: "ic_reply", text: s.r("quick_sign_in_benefit_answer"))
        AccountBenefit(icon: "ic_add", text: s.r("quick_sign_in_benefit_ask"))
        AccountBenefit(icon: "ic_comment", text: s.r("quick_sign_in_benefit_scan_answers"))
      }
      .padding(.top, Space.xl)
      if let problem = signIn.problem ?? unavailable {
        Text(problem).appFont(size: TextSize.body, weight: .bold)
          .foregroundStyle(tone("disease_red"))
          .multilineTextAlignment(.center)
          .padding(.top, Space.lg)
      }
      if signIn.busy || session.phase == .restoring {
        ProgressView().progressViewStyle(.linear).tint(tone("primary")).padding(.top, Space.lg)
      }
      AccountProviderButtons(
        busy: signIn.busy,
        yandex: { signIn.begin(.yandex, session: session) },
        email: { signIn.begin(.email, session: session) }
      )
      .padding(.top, Space.xl2)
      Button(s.r("metered_not_now")) { dismiss() }
        .appButton(.text, fullWidth: true)
        .padding(.top, Space.sm)
    }
  }

  private var unavailable: String? {
    session.phase == .unavailable ? s.text(.unavailable) : nil
  }
}

/// One row of `item_quick_benefit.xml`: a 20 icon in a 36 circle and the benefit.
private struct AccountBenefit: View {
  let icon: String
  let text: String

  var body: some View {
    HStack(spacing: Space.md) {
      ZStack {
        Circle().fill(tone("icon_bg"))
        Icon(icon, size: 20, tinted: true).foregroundStyle(tone("primary"))
      }
      .frame(width: 36, height: 36)
      Text(text).appFont(.body).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// What the account screen and the quick sign-in sheet share between a tap on a provider
/// and its request: the disclosure in front of it (Android `withAccountDisclosure`), the
/// Yandex ID web sign-in, and its failure under the buttons.
struct AccountSignInFlow {
  enum Provider: Hashable { case yandex, email }

  /// The provider whose disclosure is on screen.
  var asking: Provider?
  /// The provider the disclosure was accepted for, started once it has closed.
  var accepted: Provider?
  var busy = false
  var problem: String?

  /// Set when a provider may start right away; read by `accountDisclosure`.
  var finished: Provider?

  /// A tap on a provider button: the disclosure first unless this version was accepted.
  @MainActor mutating func begin(_ provider: Provider, session: Session) {
    problem = nil
    if session.disclosureAccepted {
      finished = provider
    } else {
      asking = provider
    }
  }

  /// Starts the Yandex ID web sign-in (run by `accountDisclosure` when `busy` turns on).
  @MainActor mutating func yandex(session: Session, store: Store) {
    // Under the UI tests there is no account service to reach.
    guard !session.demo else {
      problem = store.text(.unavailable)
      return
    }
    busy = true
  }
}

extension View {
  /// Presents the account disclosure for `flow.asking` and calls `start` with the provider
  /// once the user accepted it and the dialog has closed, or at once when it was accepted
  /// before. A Yandex start runs the web sign-in here.
  func accountDisclosure(
    _ flow: Binding<AccountSignInFlow>, start: @escaping (AccountSignInFlow.Provider) -> Void
  ) -> some View {
    modifier(AccountDisclosureHost(flow: flow, start: start))
  }
}

private struct AccountDisclosureHost: ViewModifier {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Binding var flow: AccountSignInFlow
  let start: (AccountSignInFlow.Provider) -> Void

  func body(content: Content) -> some View {
    content
      .sheet(
        item: Binding(
          get: { flow.asking.map(AccountDisclosureRequest.init) },
          set: { if $0 == nil { flow.asking = nil } }),
        onDismiss: {
          if let provider = flow.accepted {
            flow.accepted = nil
            run(provider)
          }
        }
      ) { request in
        AccountDisclosureSheet {
          session.acceptDisclosure()
          flow.accepted = request.provider
          flow.asking = nil
        }
      }
      .onChange(of: flow.finished) { _, provider in
        guard let provider else { return }
        flow.finished = nil
        run(provider)
      }
      .onChange(of: flow.busy) { _, busy in
        if busy { signInWithYandex() }
      }
  }

  private func run(_ provider: AccountSignInFlow.Provider) {
    start(provider)
  }

  private func signInWithYandex() {
    Task {
      do {
        try await session.signInWithYandex()
      } catch {
        let failure = AccountError.from(error)
        flow.problem =
          failure == .cancelled
          ? s.text(.cancelled) : s.text(AccountMessage.of(failure, action: .signIn))
      }
      flow.busy = false
    }
  }
}

private struct AccountDisclosureRequest: Identifiable {
  let provider: AccountSignInFlow.Provider
  var id: AccountSignInFlow.Provider { provider }
}

/// `dialog_account_disclosure.xml`: what an account sends where, the rules it accepts, the
/// community rules and the privacy policy, then Cancel or Accept and continue.
struct AccountDisclosureSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let accept: () -> Void
  @State private var rules = false

  var body: some View {
    SheetScaffold(s.r("account_disclosure_title"), close: { dismiss() }) {
      VStack(alignment: .leading, spacing: Space.md) {
        Text(s.r("account_disclosure_body")).appFont(.body).foregroundStyle(ink)
        Text(s.r("account_disclosure_rules_body")).appFont(size: TextSize.body, weight: .bold)
          .foregroundStyle(ink)
        Button {
          rules = true
        } label: {
          ButtonLabel(s.r("community_rules_page_title"), icon: "ic_menu_book")
        }
        .appButton(.text)
        .accessibilityIdentifier("disclosureRules")
        if let url = URL(string: s.r("consent_privacy_url")) {
          Link(destination: url) {
            Text(s.r("account_disclosure_privacy"))
          }
          .appButton(.text)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } buttons: {
      VStack(spacing: Space.sm) {
        Button(s.r("account_disclosure_acknowledge")) {
          accept()
          dismiss()
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("disclosureAccept")
        Button(s.r("cancel")) { dismiss() }
          .appButton(.text, fullWidth: true)
      }
    }
    .presentationDetents([.large])
    .sheet(isPresented: $rules) {
      NavigationStack {
        CommunityRulesView()
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button {
                rules = false
              } label: {
                Icon("ic_close", size: 22, tinted: true).foregroundStyle(ink)
              }
              .accessibilityLabel(Text(s.r("cancel")))
              .accessibilityIdentifier("rulesClose")
            }
          }
      }
    }
  }
}

/// The nickname of a new account (Android's nickname step of the quick sign-in sheet and the
/// nickname card of `AccountActivity`): the title, why it is needed, the field, Create
/// account, and Cancel and stay Guest. A nickname the provider fixed cannot be edited.
struct AccountNicknameCard: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let frozen: String?
  /// In a card on the account screen, plain in the sheet.
  var framed: Bool = true
  /// Called after the signup was cancelled.
  var cancelled: () -> Void = {}
  @State private var nickname = ""
  @State private var error: String?
  @State private var busy = false

  var body: some View {
    if framed {
      form.surfaceCard()
    } else {
      form
    }
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("account_finish_profile")).appFont(.titleLarge).foregroundStyle(ink)
      Text(s.r("account_finish_profile_body")).appFont(.body).foregroundStyle(ink)
        .padding(.top, Space.sm)
      AccountOutlinedField(
        label: s.r("account_nickname"), text: $nickname, error: error,
        content: .nickname, limit: 24, identifier: "nicknameField"
      )
      .disabled(frozen != nil || busy)
      .padding(.top, Space.lg)
      if busy {
        ProgressView().progressViewStyle(.linear).tint(tone("primary")).padding(.top, Space.md)
      }
      Button(s.r("account_create"), action: create)
        .appButton(.filled, fullWidth: true)
        .disabled(busy)
        .padding(.top, Space.lg)
        .accessibilityIdentifier("nicknameCreate")
      Button(s.r("account_cancel_signup"), action: cancel)
        .appButton(.text, fullWidth: true)
        .disabled(busy)
        .padding(.top, Space.xs)
    }
    .onAppear { if let frozen { nickname = frozen } }
  }

  private func create() {
    let typed = nickname.trimmingCharacters(in: .whitespaces)
    error = nil
    if frozen == nil, let issue = AccountPolicy.nicknameIssue(typed) {
      error = s.text(issue)
      return
    }
    busy = true
    Task {
      do {
        try await session.completeProfile(nickname: typed)
      } catch {
        self.error = s.text(AccountMessage.of(AccountError.from(error), action: .profile))
      }
      busy = false
    }
  }

  private func cancel() {
    busy = true
    Task {
      do {
        try await session.cancelSignup()
        cancelled()
      } catch {
        self.error = s.text(AccountMessage.of(AccountError.from(error), action: .other))
      }
      busy = false
    }
  }
}
