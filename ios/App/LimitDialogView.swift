import SwiftUI

/// The limit dialog on screen, if any. `Store.showLimit` sets it; the topmost
/// `signInGate()` presents it, so it opens above whatever sheet made the request.
final class LimitCenter: ObservableObject {
  static let shared = LimitCenter()
  @Published var dialog: LimitDialog?
  /// The guest tapped Sign in: the quick sign-in sheet opens once the dialog has closed.
  var signInAfter = false
}

extension Store {
  /// Shows the limit dialog (Android `MeteredAccessUi`) when `error` is a used-up daily
  /// allowance or a plan-only feature whose answer carried the quota headers. False leaves
  /// the error to the caller's usual message.
  @discardableResult func showLimit(_ error: Error) -> Bool {
    switch error {
    case APIError.quota: break
    case APIError.server(let status, _) where status == 402: break
    default: return false
    }
    guard let denial = MeteredDenial.take() else { return false }
    LimitCenter.shared.signInAfter = false
    LimitCenter.shared.dialog = LimitDialog.make(denial, plansOffered: PlanCatalog.offered)
    return true
  }
}

/// `dialog_metered_limit.xml`: the feature's icon in a 64 circle, the title, why, when the
/// allowance comes back, then See plans and Not now (or OK), and Sign in for a guest.
struct LimitDialogSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let dialog: LimitDialog
  @State private var plans = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 0) {
          IconBadge(icon: dialog.icon, size: 64, iconSize: 32, tint: tone("primary"))
          Text(s.r(dialog.title)).appFont(.titleLarge).foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .padding(.top, Space.lg)
            .accessibilityIdentifier("limitTitle")
          Text(message).appFont(.body).foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .padding(.top, Space.sm)
          if let reset {
            HStack(spacing: Space.sm) {
              Icon("ic_clock", size: 18, tinted: true).foregroundStyle(tone("primary"))
              Text(reset).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
            }
            .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
            .background(
              tone("surface_variant"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            )
            .padding(.top, Space.lg)
          }
          buttons.padding(.top, Space.xl2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Space.xl2).padding(.top, Space.xl2).padding(.bottom, Space.lg)
      }
      .pageBackground()
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(isPresented: $plans) { PlansView() }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private var buttons: some View {
    VStack(spacing: Space.sm) {
      if dialog.offerPlans {
        Button(s.r("metered_view_pro")) { plans = true }
          .appButton(.filled, fullWidth: true)
          .accessibilityIdentifier("limitPlans")
      }
      if dialog.offerSignIn {
        Button(s.r("metered_sign_in")) {
          LimitCenter.shared.signInAfter = true
          dismiss()
        }
        .appButton(dialog.offerPlans ? .outlined : .filled, fullWidth: true)
        .accessibilityIdentifier("limitSignIn")
      }
      if dialog.offerPlans {
        Button(s.r("metered_not_now")) { dismiss() }
          .appButton(.text, fullWidth: true)
          .accessibilityIdentifier("limitClose")
      } else {
        Button(s.t("OK", "ОК")) { dismiss() }
          .appButton(dialog.offerSignIn ? .text : .filled, fullWidth: true)
          .accessibilityIdentifier("limitClose")
      }
    }
  }

  private var message: String {
    guard let hint = dialog.hint else { return s.r(dialog.message) }
    return s.r(dialog.message) + " " + s.r(hint)
  }

  /// "Resets in 3 h 20 min, at 00:00".
  private var reset: String? {
    guard let at = dialog.resetAt else { return nil }
    let duration: String
    switch LimitReset.until(at, now: Date()) {
    case .soon: duration = s.r("metered_duration_soon")
    case .minutes(let minutes): duration = s.r("metered_duration_minutes", minutes)
    case .hours(let hours): duration = s.r("metered_duration_hours", hours)
    case .hoursMinutes(let hours, let minutes):
      duration = s.r("metered_duration_hours_minutes", hours, minutes)
    }
    return s.r("metered_reset_in_at", duration, at.formatted(date: .omitted, time: .shortened))
  }
}
