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

/// The plans screen (Android `ProActivity`, `PlanComparison.kt` and `activity_pro.xml`): the
/// plan status under the bar, the comparison table with its plan header fixed above the
/// scrolling rows, a guest's note and free sign-in, the refresh button for a member, the
/// price note, then the plan choice below the comparison: the monthly or yearly switch and
/// Plus or Pro with its price (a plan the account already includes is left out). Payments
/// are not open on iPhone, as on Android while `ProUi.PAYMENTS_OPEN` is false: there is no
/// subscribe button, only the note that plans cannot be bought yet. Reached only while
/// plans are on screen (`PlanCatalog.offered`).
struct PlansView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @State private var yearly = true
  /// Android `chosenTier`: Plus unless the account already has it.
  @State private var chosen = PlanTier.plus
  @State private var refreshing = false
  @State private var notice: String?

  init() {}

  private let catalog = PlanCatalog.bundled

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(status).appFont(.body).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.gutter).padding(.bottom, Space.sm)
        .accessibilityIdentifier("plansStatus")
      if catalog != nil {
        PlanComparisonHeader().padding(.horizontal, Space.gutter)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if let catalog {
            PlanComparisonRows(catalog: catalog)
              .accessibilityElement(children: .contain)
              .accessibilityIdentifier("plansComparison")
          }
          if !session.signedIn {
            Text(s.r("plan_free_guest_note")).appFont(.caption).foregroundStyle(ink)
              .padding(.top, Space.md)
            Button(s.r("plan_free_sign_in")) {
              Task { _ = await session.requireAccount(.plans) }
            }
            .appButton(.filled, fullWidth: true)
            .padding(.top, Space.md)
            .accessibilityIdentifier("plansSignIn")
          }
          if refreshing {
            ProgressView().tint(tone("primary"))
              .frame(maxWidth: .infinity)
              .padding(.top, Space.lg)
          }
          if session.signedIn {
            Button(s.r("pro_refresh"), action: refresh)
              .appButton(.text, fullWidth: true)
              .disabled(refreshing)
              .padding(.top, Space.sm)
              .accessibilityIdentifier("plansRefresh")
          }
          Text(s.r("pro_renewal_disclosure")).appFont(.caption).foregroundStyle(ink)
            .multilineTextAlignment(.center).lineSpacing(2)
            .frame(maxWidth: .infinity)
            .padding(.top, Space.md)
          if let catalog, !options.isEmpty {
            controls(catalog).padding(.top, Space.lg)
          }
        }
        .padding(.horizontal, Space.gutter).padding(.bottom, Space.xl3)
      }
    }
    .pageTitle(s.r("compare_title"))
    .snackbar($notice)
    .task { _ = await session.loadEntitlements() }
  }

  /// `ProActivity.renderEntitlement`: the paid plan with its end date, or what is known.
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

  // MARK: choosing a plan

  /// The paid plans the account does not already include (`shouldShowPlanCard`).
  private var options: [PlanTier] {
    let current = PlanTier(rawValue: session.tier.rawValue) ?? .free
    return [PlanTier.plus, .pro].filter { $0 > current }
  }

  /// `ProActivity.selectTier`: Pro once Plus is left out; no change while refreshing.
  private var choice: Binding<PlanTier> {
    Binding(
      get: { options.contains(chosen) ? chosen : (options.first ?? .pro) },
      set: { tier in
        guard !refreshing else { return }
        withAnimation(.easeOut(duration: 0.18)) { chosen = tier }
      })
  }

  /// `plan_controls`: the period switch and its hint, Plus or Pro with the price for that
  /// period (`compare_choice`), and the note that payments are not open (`sales_closed`).
  private func controls(_ catalog: PlanCatalog) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      SegmentedChoice(
        options: [false, true], selection: $yearly,
        label: { (year: Bool) -> String in year ? s.r("pro_yearly") : s.r("pro_monthly") },
        look: .pill
      )
      .padding(.top, Space.xs)
      .accessibilityIdentifier("plansPeriod")
      Text(yearly ? s.r("pro_yearly_hint") : s.r("plan_monthly_hint"))
        .appFont(.caption).foregroundStyle(ink)
        .padding(.top, Space.xs)
      SegmentedChoice(
        options: options, selection: choice,
        label: { (tier: PlanTier) -> String in
          s.r("compare_choice", title(tier), price(tier, catalog) ?? "")
        },
        look: .pill
      )
      .padding(.top, 6)
      .accessibilityIdentifier("plansChoice")
      Text(s.r("plan_payments_soon")).appFont(.caption).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .accessibilityIdentifier("plansSalesClosed")
    }
    .padding(.vertical, Space.sm)
  }

  private func title(_ tier: PlanTier) -> String {
    tier == .pro ? s.r("plan_pro_title") : s.r("plan_plus_title")
  }

  /// `SubscriptionCatalog.price`: `NumberFormat.getCurrencyInstance(locale)` with 0 to 2
  /// fraction digits, for the period on screen.
  private func price(_ tier: PlanTier, _ catalog: PlanCatalog) -> String? {
    guard let amount = catalog.price(tier, yearly: yearly) else { return nil }
    let format = NumberFormatter()
    format.numberStyle = .currency
    format.currencyCode = catalog.currency
    format.locale = Locale(identifier: s.locale)
    format.minimumFractionDigits = 0
    format.maximumFractionDigits = 2
    return format.string(from: amount as NSDecimalNumber)
  }

  private func refresh() {
    refreshing = true
    Task {
      let refreshed = await session.loadEntitlements()
      notice = !refreshed ? s.r("pro_verification_unavailable") : s.r("pro_refresh_success")
      refreshing = false
    }
  }
}

// MARK: the comparison table

/// One cell of `PlanComparison.kt`: a limit or a word, `INCLUDED` (a check) or `NONE`.
private enum PlanComparisonValue: Hashable {
  case text(String)
  case included
  case notIncluded
}

/// Android's comparison row: a horizontal `LinearLayout` with weights 43 for the feature
/// and 19 for each plan, every cell as tall as the tallest, so the header and the rows keep
/// the same columns and the Pro column's tint runs the full height.
private struct PlanComparisonRowLayout: Layout {
  private let weights: [CGFloat] = [43, 19, 19, 19]

  private func share(_ index: Int, of width: CGFloat) -> CGFloat {
    width * (index < weights.count ? weights[index] : 0) / weights.reduce(0, +)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 320
    var height: CGFloat = 0
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(ProposedViewSize(width: share(index, of: width), height: nil))
      height = max(height, size.height)
    }
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var x = bounds.minX
    for index in subviews.indices {
      let width = share(index, of: bounds.width)
      subviews[index].place(
        at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
        proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width
    }
  }
}

/// The column titles with the plan icons above them, fixed above the scrolling rows
/// (`comparison_header`), and the rule under them.
private struct PlanComparisonHeader: View {
  @EnvironmentObject var s: Store

  var body: some View {
    VStack(spacing: 0) {
      PlanComparisonRowLayout {
        Text(s.r("compare_feature")).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
          .padding(.vertical, Space.sm).padding(.trailing, Space.sm)
          .frame(maxWidth: .infinity, minHeight: 48, maxHeight: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        column(s.r("compare_free"), Icon("ic_plan_free", size: 24, tinted: true))
        column(s.r("plan_plus_title"), Icon("ic_plan_plus", size: 24, tinted: true))
        column(s.r("plan_pro_title"), Icon("ic_plan_pro", size: 24, tinted: true))
          .background(tone("surface_variant"))
      }
      Hairline()
    }
  }

  private func column(_ title: String, _ icon: Icon) -> some View {
    VStack(spacing: Space.xs) {
      icon.foregroundStyle(tone("primary_dark"))
      Text(title).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
        .multilineTextAlignment(.center)
    }
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, minHeight: 48, maxHeight: .infinity)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

/// The feature rows (`comparison_rows`). The daily limits come from the catalogue (the
/// account service's quota policy), never from Swift; VoiceOver reads a feature with all
/// three plans at once, as Android's row description does.
private struct PlanComparisonRows: View {
  @EnvironmentObject var s: Store
  let catalog: PlanCatalog

  private struct Row: Identifiable {
    let feature: String
    let values: [PlanComparisonValue]
    var id: String { feature }
  }

  var body: some View {
    VStack(spacing: 0) {
      ForEach(rows) { row in
        PlanComparisonRowLayout {
          Text(row.feature).appFont(.body).foregroundStyle(ink)
            .padding(.vertical, Space.sm).padding(.trailing, Space.sm)
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: .infinity, alignment: .leading)
          ForEach(Array(row.values.enumerated()), id: \.offset) { index, value in
            cell(value)
              .padding(.vertical, Space.sm)
              .frame(maxWidth: .infinity, minHeight: 48, maxHeight: .infinity)
              .background(index == row.values.count - 1 ? tone("surface_variant") : Color.clear)
          }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken(row)))
        Hairline()
      }
    }
  }

  @ViewBuilder private func cell(_ value: PlanComparisonValue) -> some View {
    switch value {
    case .text(let text):
      Text(text).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
        .multilineTextAlignment(.center)
    case .included:
      Icon("ic_check", size: 20, tinted: true).foregroundStyle(tone("primary_dark"))
    case .notIncluded:
      // Android draws a long dash; UI text has none, so the plain hyphen stands in.
      Text("-").appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
    }
  }

  /// `PlanComparison.feature`, in Android's order.
  private var rows: [Row] {
    func limits(_ feature: String) -> [PlanComparisonValue] {
      [PlanTier.free, .plus, .pro].map { tier in
        catalog.limit(tier, feature).map { PlanComparisonValue.text(String($0)) } ?? .notIncluded
      }
    }
    return [
      Row(feature: s.r("compare_scans"), values: limits("gamma_analysis")),
      Row(feature: s.r("compare_live"), values: limits("live_scan")),
      Row(feature: s.r("compare_doctor"), values: limits("ai_doctor")),
      Row(feature: s.r("compare_identify"), values: limits("plant_identification")),
      Row(feature: s.r("compare_frontier"), values: limits("frontier_analysis")),
      Row(feature: s.r("compare_lunar"), values: [.notIncluded, .included, .included]),
      Row(
        feature: s.r("compare_priority"),
        values: [.notIncluded, .text(s.r("compare_high")), .text(s.r("compare_top"))]),
      Row(feature: s.r("compare_better"), values: [.notIncluded, .included, .included]),
      Row(feature: s.r("compare_steps"), values: [.notIncluded, .notIncluded, .included]),
      Row(feature: s.r("plan_benefit_future"), values: [.notIncluded, .included, .included]),
    ]
  }

  /// "Cloud scans / day, Free 15, Plus 30, Pro 60".
  private func spoken(_ row: Row) -> String {
    let titles = [s.r("compare_free"), s.r("plan_plus_title"), s.r("plan_pro_title")]
    let plans = zip(titles, row.values).map { title, value -> String in
      switch value {
      case .text(let text): return title + " " + text
      case .included: return title + " " + s.r("compare_included")
      case .notIncluded: return title + " " + s.r("compare_none")
      }
    }
    return ([row.feature] + plans).joined(separator: ", ")
  }
}
