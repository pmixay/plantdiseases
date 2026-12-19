import SwiftUI

extension PlanCatalog {
  /// The `plans` key of the bundled `AndroidContent.json`, written by `android_content.py`.
  static let bundled: PlanCatalog? = {
    guard let url = Bundle.main.url(forResource: "AndroidContent", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? PlanCatalog.decode(data)
  }()

  /// Whether plans are on screen (Android `ProUi.ENABLED`); no bundled file means no.
  static var offered: Bool { bundled?.plansOffered == true }
}

/// The plans screen (Android `ProActivity` and `activity_pro.xml`): the hero with the plan
/// status, the monthly or yearly switch, the Free, Plus and Pro cards side by side (a card
/// the plan already includes is left out), the payment note and the refresh button.
/// Payments are not open (Android `ProUi.PAYMENTS_OPEN = false`): a purchase tap says so,
/// or asks a guest to sign in first.
struct PlansView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @State private var yearly = true
  @State private var refreshing = false
  @State private var notice: String?

  init() {}

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        hero
        Text(s.r("pro_choose_plan")).appFont(.headline).foregroundStyle(ink)
          .padding(.top, Space.lg)
        SegmentedChoice(
          options: [false, true], selection: $yearly,
          label: { (year: Bool) -> String in year ? s.r("pro_yearly") : s.r("pro_monthly") },
          look: .pill
        )
        .padding(.top, Space.md)
        .accessibilityIdentifier("plansPeriod")
        Text(yearly ? s.r("pro_yearly_hint") : s.r("plan_monthly_hint"))
          .appFont(.caption).foregroundStyle(ink)
          .padding(.top, Space.sm)
        if let catalog = PlanCatalog.bundled {
          PlansPager(catalog: catalog, yearly: yearly, purchase: purchase)
            .padding(.top, Space.md)
        }
        billing
          .padding(.top, Space.lg)
      }
      .padding(.horizontal, Space.gutter).padding(.top, Space.sm).padding(.bottom, Space.xl3)
    }
    .pageBackground()
    .pageTitle(s.r("pro_title"))
    .snackbar($notice)
    .task { await session.loadEntitlements() }
  }

  private var hero: some View {
    VStack(alignment: .leading, spacing: 0) {
      IconBadge(icon: "ic_moon", size: 56, tint: tone("primary"))
      Text(s.r("pro_eyebrow")).appFont(.caption).tracking(1).foregroundStyle(ink)
        .padding(.top, Space.md)
      Text(s.r("pro_hero_title")).appFont(size: 28, weight: .black).foregroundStyle(ink)
        .padding(.top, Space.sm)
      Text(s.r("pro_hero_body")).appFont(.body).foregroundStyle(ink)
        .padding(.top, Space.sm)
      Text(status).appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink)
        .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
        .background(tone("glass_dark_scrim_strong"), in: Capsule())
        .overlay(Capsule().strokeBorder(tone("glass_stroke_strong"), lineWidth: Stroke.hairline))
        .padding(.top, Space.lg)
        .accessibilityIdentifier("plansStatus")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// `ProActivity.renderStatus`: the paid plan with its end date, or what is known.
  private var status: String {
    let until = session.entitlements?.valid_until.flatMap(AccountDate.parse)
      .map { $0.formatted(date: .abbreviated, time: .omitted) }
    switch session.tier {
    case .pro:
      if let until { return s.r("pro_status_active_until", until) }
      return s.r("pro_status_active")
    case .plus:
      if let until { return s.r("plan_status_plus_active_until", until) }
      return s.r("plan_status_plus_active")
    case .free:
      if session.phase == .unavailable { return s.r("pro_status_unavailable") }
      if session.signedIn && session.entitlements == nil { return s.r("pro_status_checking") }
      return s.r("pro_status_free")
    }
  }

  /// The billing message and, for a member, the refresh button.
  private var billing: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text(s.r("plan_payments_soon")).appFont(.body).foregroundStyle(ink)
      if session.signedIn {
        Button(action: refresh) {
          Text(s.r("pro_refresh"))
        }
        .appButton(.outlined, fullWidth: true)
        .disabled(refreshing)
        .accessibilityIdentifier("plansRefresh")
      }
      Text(s.r("pro_renewal_disclosure")).appFont(.caption).foregroundStyle(ink)
    }
  }

  private func purchase() {
    guard session.signedIn else {
      notice = s.r("pro_sign_in_required")
      Task { _ = await session.requireAccount(.plans) }
      return
    }
    notice = s.r("plan_payments_soon")
  }

  private func refresh() {
    refreshing = true
    Task {
      await session.loadEntitlements()
      notice = session.entitlements == nil ? s.r("pro_verification_unavailable") : s.r("pro_refresh_success")
      refreshing = false
    }
  }
}

/// The plan cards, 82% of the width each, snapping as they scroll.
private struct PlansPager: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let catalog: PlanCatalog
  let yearly: Bool
  let purchase: () -> Void

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: Space.md) {
        ForEach(tiers, id: \.self) { tier in
          PlanCard(catalog: catalog, tier: tier, yearly: yearly, purchase: purchase)
            .containerRelativeFrame(.horizontal) { width, _ in width * 0.82 }
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.viewAligned)
    .scrollClipDisabled()
  }

  /// A card is shown while the member's plan does not already include it.
  private var tiers: [PlanTier] {
    let current = PlanTier(rawValue: session.tier.rawValue) ?? .free
    return PlanTier.allCases.filter { $0 >= current }
  }
}

/// One plan: its icon, name and tagline, the benefits, then the price and the button
/// (paid plans), or the guest note and the free sign-in (Free).
private struct PlanCard: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let catalog: PlanCatalog
  let tier: PlanTier
  let yearly: Bool
  let purchase: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        Icon(icon, size: 52)
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(title).appFont(.headline).foregroundStyle(ink)
          Text(tagline).appFont(.bodySmall).foregroundStyle(ink)
        }
      }
      .padding(.bottom, Space.xs)
      ForEach(benefits, id: \.self) { benefit in
        HStack(alignment: .top, spacing: Space.sm) {
          Icon("ic_check", size: 20, tinted: true).foregroundStyle(tone("primary"))
          Text(benefit).appFont(.bodySmall).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      Spacer(minLength: Space.md)
      footer
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .surfaceCard(strong: tier != .free)
    .accessibilityIdentifier("plan_\(tier.rawValue)")
  }

  @ViewBuilder private var footer: some View {
    if tier == .free {
      if session.signedIn {
        Text(s.r("plan_current")).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
      } else {
        Text(s.r("plan_free_guest_note")).appFont(.caption).foregroundStyle(ink)
        Button(s.r("plan_free_sign_in")) {
          Task { _ = await session.requireAccount(.plans) }
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("plansSignIn")
      }
    } else {
      if let price = price {
        Text(price).appFont(size: TextSize.headline, weight: .bold).foregroundStyle(ink)
      }
      Button(button, action: purchase)
        .appButton(.filled, fullWidth: true)
    }
  }

  private var icon: String {
    switch tier {
    case .free: return "ic_plan_free"
    case .plus: return "ic_plan_plus"
    case .pro: return "ic_plan_pro"
    }
  }

  private var title: String {
    switch tier {
    case .free: return s.r("plan_free_title")
    case .plus: return s.r("plan_plus_title")
    case .pro: return s.r("plan_pro_title")
    }
  }

  private var tagline: String {
    switch tier {
    case .free: return s.r("plan_free_tagline")
    case .plus: return s.r("plan_plus_tagline")
    case .pro: return s.r("plan_pro_tagline")
    }
  }

  private var benefits: [String] {
    switch tier {
    case .free:
      return [
        s.r("plan_free_benefit_aqua"), s.r("plan_free_benefit_scans"), s.r("plan_free_benefit_doctor"),
        s.r("plan_free_benefit_identify"), s.r("plan_free_benefit_frontier"),
      ]
    case .plus:
      return [
        s.r("plan_plus_benefit_lunar"), s.r("plan_plus_benefit_scans"), s.r("plan_plus_benefit_doctor"),
        s.r("plan_plus_benefit_doctor_quality"), s.r("plan_plus_benefit_identify"),
        s.r("plan_plus_benefit_frontier"), s.r("plan_plus_benefit_priority"), s.r("plan_benefit_future"),
      ]
    case .pro:
      return [
        s.r("plan_pro_benefit_everything"), s.r("plan_pro_benefit_scans"), s.r("plan_pro_benefit_doctor"),
        s.r("plan_pro_benefit_doctor_quality"), s.r("plan_pro_benefit_identify"),
        s.r("plan_pro_benefit_frontier"), s.r("plan_pro_benefit_priority"), s.r("plan_benefit_future"),
      ]
    }
  }

  private var button: String {
    tier == .pro && session.tier == .plus ? s.r("plan_upgrade_to_pro") : s.r("pro_subscribe")
  }

  /// `NumberFormat.getCurrencyInstance(locale)` with 0 to 2 fraction digits.
  private var price: String? {
    guard let amount = catalog.price(tier, yearly: yearly) else { return nil }
    let format = NumberFormatter()
    format.numberStyle = .currency
    format.currencyCode = catalog.currency
    format.locale = Locale(identifier: s.locale)
    format.minimumFractionDigits = 0
    format.maximumFractionDigits = 2
    return format.string(from: amount as NSDecimalNumber)
  }
}
