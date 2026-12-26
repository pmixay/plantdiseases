import SwiftUI

/// Email sign-in (Android `EmailAuthActivity` and `EmailAuthController`): sign-in and
/// registration under one segmented switch, the six-digit code of a registration, and the
/// password reset. The registration's code step is the session's `.verification` phase; once
/// the account needs its nickname or is signed in, the screen closes and the screen below
/// carries on, as Android's activity finishes with its result.
struct EmailAuthView: View {
  enum Step: Hashable { case signIn, signUp, resetRequest, resetConfirm }
  enum Field: Hashable { case email, password, confirm, code }

  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  @State private var step = Step.signIn
  @State private var signInEmail = ""
  @State private var signUpEmail = ""
  @State private var resetEmail = ""
  @State private var password = ""
  @State private var confirm = ""
  @State private var code = ""
  @State private var pendingEmail = ""
  /// The token of the last reset request: the mailed code works only with it.
  @State private var resetToken: String?
  @State private var codeMinutes = 15
  @State private var fieldErrors = [Field: String]()
  @State private var banner: String?
  @State private var busy = false
  @State private var notice: String?

  /// False where the view is the root of a sheet: the sheet decides when it closes.
  private let closesWhenDone: Bool

  init(closesWhenDone: Bool = true) {
    self.closesWhenDone = closesWhenDone
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text(subtitle).appFont(.body).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let banner {
          AccountErrorBanner(text: banner).padding(.top, Space.md)
        }
        card.padding(.top, Space.lg)
      }
      .padding(.horizontal, Space.gutter).padding(.top, Space.sm).padding(.bottom, Space.xl3)
      .disabled(busy)
    }
    .scrollDismissesKeyboard(.interactively)
    .pageTitle(title)
    .overlay(alignment: .top) {
      if busy { ProgressView().progressViewStyle(.linear).tint(tone("primary")) }
    }
    .snackbar($notice)
    .onChange(of: banner) { _, problem in
      if let problem { notice = problem }
    }
    .onChange(of: session.phase) { _, phase in
      guard closesWhenDone else { return }
      switch phase {
      case .member, .profileRequired: dismiss()
      default: break
      }
    }
  }

  // MARK: Steps

  private var verification: VerificationStep? {
    if case .verification(let step) = session.phase { return step }
    return nil
  }

  private var title: String {
    if verification != nil { return s.r("email_auth_verify_title") }
    switch step {
    case .signIn: return s.r("email_auth_sign_in_title")
    case .signUp: return s.r("email_auth_sign_up_title")
    case .resetRequest: return s.r("email_auth_reset_title")
    case .resetConfirm: return s.r("email_auth_reset_confirm_title")
    }
  }

  private var subtitle: String {
    if let verification {
      return s.r("email_auth_verify_body", verification.email, verification.minutes)
    }
    switch step {
    case .signIn: return s.r("email_auth_sign_in_subtitle")
    case .signUp: return s.r("email_auth_sign_up_subtitle")
    case .resetRequest: return s.r("email_auth_reset_subtitle")
    case .resetConfirm: return s.r("email_auth_reset_confirm_body", pendingEmail, codeMinutes)
    }
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      if verification != nil {
        codeGroup
      } else {
        if step == .signIn || step == .signUp {
          SegmentedChoice(
            options: [Step.signIn, Step.signUp],
            selection: Binding(get: { step }, set: { switchTab($0) }),
            label: { (option: Step) -> String in
              option == .signIn ? s.r("email_auth_tab_sign_in") : s.r("email_auth_tab_sign_up")
            }
          )
          .padding(.bottom, Space.lg)
        }
        group
      }
    }
    .surfaceCard()
  }

  @ViewBuilder private var group: some View {
    switch step {
    case .signIn: signInGroup
    case .signUp: signUpGroup
    case .resetRequest: resetRequestGroup
    case .resetConfirm: resetConfirmGroup
    }
  }

  private var signInGroup: some View {
    VStack(alignment: .leading, spacing: 0) {
      AccountOutlinedField(
        label: s.r("account_email"), text: $signInEmail, error: fieldErrors[.email],
        content: .emailAddress, keyboard: .emailAddress, limit: 254, identifier: "emailField")
      AccountOutlinedField(
        label: s.r("account_password"), text: $password, error: fieldErrors[.password],
        secure: true, content: .password, limit: 128, identifier: "passwordField"
      )
      .padding(.top, Space.md)
      .submitLabel(.done)
      .onSubmit(submitSignIn)
      Button(s.r("email_auth_forgot_password")) {
        let typed = signInEmail.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty { resetEmail = typed }
        show(.resetRequest)
      }
      .appButton(.text)
      .padding(.top, Space.xs)
      Button(s.r("email_auth_sign_in_submit"), action: submitSignIn)
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("emailSubmit")
        .padding(.top, Space.sm)
    }
  }

  private var signUpGroup: some View {
    VStack(alignment: .leading, spacing: 0) {
      AccountOutlinedField(
        label: s.r("account_email"), text: $signUpEmail, error: fieldErrors[.email],
        content: .emailAddress, keyboard: .emailAddress, limit: 254)
      AccountOutlinedField(
        label: s.r("account_password"), text: $password, error: fieldErrors[.password],
        secure: true, content: .newPassword, limit: 128
      )
      .padding(.top, Space.md)
      Text(s.r("account_password_requirements")).appFont(.caption).foregroundStyle(ink)
        .padding(.top, Space.xs)
      AccountOutlinedField(
        label: s.r("email_auth_confirm_password"), text: $confirm, error: fieldErrors[.confirm],
        secure: true, content: .newPassword, limit: 128
      )
      .padding(.top, Space.md)
      .submitLabel(.done)
      .onSubmit(submitSignUp)
      Button(s.r("email_auth_send_code"), action: submitSignUp)
        .appButton(.filled, fullWidth: true)
        .padding(.top, Space.lg)
    }
  }

  private var codeGroup: some View {
    VStack(alignment: .leading, spacing: 0) {
      AccountOutlinedField(
        label: s.r("email_auth_code_hint"), text: $code, error: fieldErrors[.code],
        content: .oneTimeCode, keyboard: .numberPad, limit: 6, large: true)
      Text(s.r("email_auth_code_caption")).appFont(.caption).foregroundStyle(ink)
        .padding(.top, Space.xs)
      Button(s.r("email_auth_verify_submit"), action: submitCode)
        .appButton(.filled, fullWidth: true)
        .padding(.top, Space.lg)
      Button(s.r("email_auth_change_email")) {
        clearErrors()
        code = ""
        Task { await session.cancelVerification() }
        show(.signUp)
      }
      .appButton(.text, fullWidth: true)
      .padding(.top, Space.xs)
    }
  }

  private var resetRequestGroup: some View {
    VStack(alignment: .leading, spacing: 0) {
      AccountOutlinedField(
        label: s.r("account_email"), text: $resetEmail, error: fieldErrors[.email],
        content: .emailAddress, keyboard: .emailAddress, limit: 254
      )
      .submitLabel(.send)
      .onSubmit(submitResetRequest)
      Button(s.r("email_auth_reset_send"), action: submitResetRequest)
        .appButton(.filled, fullWidth: true)
        .padding(.top, Space.lg)
      Button(s.r("email_auth_reset_have_code"), action: openResetConfirm)
        .appButton(.text, fullWidth: true)
        .padding(.top, Space.xs)
    }
  }

  private var resetConfirmGroup: some View {
    VStack(alignment: .leading, spacing: 0) {
      AccountOutlinedField(
        label: s.r("email_auth_code_hint"), text: $code, error: fieldErrors[.code],
        content: .oneTimeCode, keyboard: .numberPad, limit: 6, large: true)
      Text(s.r("email_auth_code_caption")).appFont(.caption).foregroundStyle(ink)
        .padding(.top, Space.xs)
      AccountOutlinedField(
        label: s.r("email_auth_new_password"), text: $password, error: fieldErrors[.password],
        secure: true, content: .newPassword, limit: 128
      )
      .padding(.top, Space.md)
      Text(s.r("account_password_requirements")).appFont(.caption).foregroundStyle(ink)
        .padding(.top, Space.xs)
      AccountOutlinedField(
        label: s.r("email_auth_confirm_password"), text: $confirm, error: fieldErrors[.confirm],
        secure: true, content: .newPassword, limit: 128
      )
      .padding(.top, Space.md)
      .submitLabel(.done)
      .onSubmit(submitResetConfirm)
      Button(s.r("email_auth_reset_submit"), action: submitResetConfirm)
        .appButton(.filled, fullWidth: true)
        .padding(.top, Space.lg)
      Button(s.r("email_auth_reset_request_again")) { show(.resetRequest) }
        .appButton(.text, fullWidth: true)
        .padding(.top, Space.xs)
    }
  }

  // MARK: Actions (Android `EmailAuthController`)

  private func switchTab(_ target: Step) {
    guard target != step else { return }
    if target == .signIn {
      let typed = signUpEmail.trimmingCharacters(in: .whitespaces)
      if !typed.isEmpty { signInEmail = typed }
    } else {
      let typed = signInEmail.trimmingCharacters(in: .whitespaces)
      if !typed.isEmpty { signUpEmail = typed }
    }
    show(target)
  }

  /// A new step starts without passwords or errors.
  private func show(_ target: Step) {
    password = ""
    confirm = ""
    clearErrors()
    step = target
  }

  private func clearErrors() {
    fieldErrors = [:]
    banner = nil
  }

  private func fieldError(_ field: Field, _ message: AccountMessage) {
    fieldErrors[field] = s.text(message)
  }

  private func submitSignIn() {
    let email = signInEmail.trimmingCharacters(in: .whitespaces)
    let typed = password
    password = ""
    clearErrors()
    if let issue = AccountPolicy.credentialIssue(email: email, password: typed) {
      return fieldError(issue.0 == .email ? .email : .password, issue.1)
    }
    run(.signIn) { try await session.signIn(email: email, password: typed) }
  }

  private func submitSignUp() {
    let email = signUpEmail.trimmingCharacters(in: .whitespaces)
    let typed = password
    let again = confirm
    password = ""
    confirm = ""
    clearErrors()
    guard AccountPolicy.emailIsValid(email) else { return fieldError(.email, .emailInvalid) }
    if let issue = AccountPolicy.newPasswordIssue(typed, confirm: again) {
      return fieldError(issue.0 == .confirm ? .confirm : .password, issue.1)
    }
    run(.register) {
      try await session.register(email: email, password: typed)
      code = ""
    }
  }

  private func submitCode() {
    clearErrors()
    guard AccountPolicy.codeIsValid(code) else { return fieldError(.code, .codeInvalid) }
    let typed = code.trimmingCharacters(in: .whitespaces)
    run(.verify) { try await session.verify(code: typed) }
  }

  private func submitResetRequest() {
    let email = resetEmail.trimmingCharacters(in: .whitespaces)
    clearErrors()
    guard AccountPolicy.emailIsValid(email) else { return fieldError(.email, .emailInvalid) }
    run(.resetRequest) {
      let answer = try await session.requestPasswordReset(email: email)
      pendingEmail = email
      resetToken = answer.token
      codeMinutes = max(1, (answer.expiresIn + 59) / 60)
      code = ""
      show(.resetConfirm)
    }
  }

  private func openResetConfirm() {
    let email = resetEmail.trimmingCharacters(in: .whitespaces)
    clearErrors()
    guard AccountPolicy.emailIsValid(email) else { return fieldError(.email, .emailInvalid) }
    // The last request's code works only with its token, which stays for its address.
    if email.lowercased() != pendingEmail.lowercased() { resetToken = nil }
    pendingEmail = email
    codeMinutes = 15
    code = ""
    show(.resetConfirm)
  }

  private func submitResetConfirm() {
    let typedCode = code.trimmingCharacters(in: .whitespaces)
    let typed = password
    let again = confirm
    password = ""
    confirm = ""
    clearErrors()
    guard AccountPolicy.codeIsValid(typedCode) else { return fieldError(.code, .codeInvalid) }
    if let issue = AccountPolicy.newPasswordIssue(typed, confirm: again) {
      return fieldError(issue.0 == .confirm ? .confirm : .password, issue.1)
    }
    let email = pendingEmail.isEmpty ? resetEmail.trimmingCharacters(in: .whitespaces) : pendingEmail
    guard AccountPolicy.emailIsValid(email) else {
      show(.resetRequest)
      return fieldError(.email, .emailInvalid)
    }
    run(.resetConfirm) {
      try await session.confirmPasswordReset(
        email: email, code: typedCode, newPassword: typed, token: resetToken)
      resetToken = nil
      notice = s.text(.resetDone)
      signInEmail = email
      code = ""
      show(.signIn)
    }
  }

  /// One request at a time; a failure is the banner above the card, as on Android.
  private func run(_ action: AccountAction, _ work: @escaping () async throws -> Void) {
    guard !busy else { return }
    if session.demo {
      banner = s.text(.unavailable)
      return
    }
    busy = true
    Task {
      do {
        try await work()
      } catch {
        banner = s.text(AccountMessage.of(AccountError.from(error), action: action))
      }
      busy = false
    }
  }
}

extension Store {
  /// An account message in the app's language: Android's string, or the iPhone's own text
  /// where Android has none.
  func text(_ message: AccountMessage) -> String {
    if let name = message.resource { return r(name) }
    return message.fallback(ru: russian)
  }
}

/// `App.TextInputLayout.Outlined` for account forms: the design system's outlined field
/// (`OutlinedField`) with what sign-in needs on top: a secure entry, the keyboard and the
/// autofill kind, and the large centred digits of a code field. The error sits under it in
/// `disease_red`, otherwise the helper text.
struct AccountOutlinedField: View {
  let label: String
  @Binding var text: String
  var error: String? = nil
  var helper: String? = nil
  var secure: Bool = false
  var content: UITextContentType? = nil
  var keyboard: UIKeyboardType = .default
  var limit: Int? = nil
  /// The code field: 24 bold digits in the middle.
  var large: Bool = false
  /// The colour behind the field, so the label's cut-out matches (a card by default).
  var surface: Color = tone("surface_container_low")
  var identifier: String? = nil
  @Environment(\.dynamicTypeSize) private var typeSize
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      if typeSize.isAccessibilitySize {
        Text(label).appFont(.caption).foregroundStyle(labelInk).accessibilityHidden(true)
      }
      field
        .foregroundStyle(ink)
        .textContentType(content)
        .keyboardType(keyboard)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .focused($focused)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier ?? "")
        .padding(.horizontal, Space.lg).padding(.vertical, 14)
        .frame(minHeight: 56)
        .overlay(
          RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder(outline, lineWidth: focused || error != nil ? Stroke.focus : Stroke.hairline)
        )
        .overlay(alignment: .topLeading) {
          if !typeSize.isAccessibilitySize {
            Text(label).appFont(.caption).foregroundStyle(labelInk)
              .padding(.horizontal, Space.xs).background(surface)
              .offset(x: Space.md, y: -8)
              .accessibilityHidden(true)
          }
        }
        .padding(.top, 8)
      if let error {
        Text(error).appFont(.caption).foregroundStyle(tone("disease_red"))
          .padding(.horizontal, Space.lg)
      } else if let helper {
        Text(helper).appFont(.caption).foregroundStyle(ink)
          .padding(.horizontal, Space.lg)
      }
    }
    .onChange(of: text) { _, new in
      if let limit, new.count > limit { text = String(new.prefix(limit)) }
    }
  }

  @ViewBuilder private var field: some View {
    if large {
      input.appFont(size: TextSize.headline, weight: .bold).multilineTextAlignment(.center)
    } else {
      input.appFont(.body)
    }
  }

  @ViewBuilder private var input: some View {
    if secure {
      SecureField("", text: $text)
    } else {
      TextField("", text: $text)
    }
  }

  private var outline: Color {
    if error != nil { return tone("disease_red") }
    return focused ? tone("primary") : tone("card_stroke")
  }

  private var labelInk: Color {
    if error != nil { return tone("disease_red") }
    return focused ? tone("primary") : ink
  }
}

/// `bg_email_error`: a failed request above the form, 13 bold in ink on `disease_red_bg`
/// with a `disease_red` hairline.
struct AccountErrorBanner: View {
  let text: String

  var body: some View {
    Text(text).appFont(size: TextSize.bodySmall, weight: .bold).foregroundStyle(ink)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Space.md)
      .background(
        tone("disease_red_bg"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
          .strokeBorder(tone("disease_red"), lineWidth: Stroke.hairline)
      )
      .accessibilityIdentifier("accountError")
  }
}

/// `App.Button.Yandex`: Yandex ID's own button look, black with white 16 medium text, a
/// pill 56 high, the multi-colour `ic_yandex_id` at 26 before the label.
struct AccountYandexButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .appFont(size: TextSize.titleSmall, weight: .medium)
      .foregroundStyle(tone("yandex_button_on_background"))
      .padding(.horizontal, Space.lg)
      .frame(maxWidth: .infinity, minHeight: 56)
      .background(
        configuration.isPressed ? tone("yandex_button_ripple") : tone("yandex_button_background"),
        in: Capsule()
      )
      .contentShape(Capsule())
  }
}

/// `App.Button.ProviderOutlined`: a `surface` pill 56 high with the `card_stroke` outline,
/// the label and its 22 icon in ink (sign in with email).
struct AccountProviderButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .appFont(size: TextSize.titleSmall, weight: .medium)
      .foregroundStyle(ink)
      .padding(.horizontal, Space.lg)
      .frame(maxWidth: .infinity, minHeight: 56)
      .background(
        configuration.isPressed ? tone("surface_container") : tone("surface"), in: Capsule()
      )
      .overlay(Capsule().strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
      .contentShape(Capsule())
  }
}

/// The two sign-in buttons of the account screen and the quick sign-in sheet.
struct AccountProviderButtons: View {
  @EnvironmentObject var s: Store
  var busy: Bool = false
  let yandex: () -> Void
  let email: () -> Void

  var body: some View {
    VStack(spacing: Space.sm) {
      Button(action: yandex) {
        HStack(spacing: Space.md) {
          Icon("ic_yandex_id", size: 26)
          Text(s.r("account_continue_yandex"))
        }
      }
      .buttonStyle(AccountYandexButtonStyle())
      .accessibilityIdentifier("yandexSignIn")
      Button(action: email) {
        HStack(spacing: Space.md) {
          Icon("ic_mail", size: 22, tinted: true)
          Text(s.r("account_email_sign_in"))
        }
      }
      .buttonStyle(AccountProviderButtonStyle())
      .accessibilityIdentifier("emailSignIn")
    }
    .disabled(busy)
  }
}
