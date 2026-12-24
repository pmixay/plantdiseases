import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A daily allowance the app API refused, read from the answer as Android's
/// `meteredDenialOrNull` reads it: a 402 always, a 429 only when it carries the whole quota
/// header tuple (an ordinary anti-abuse 429 does not). The request names the allowance, and
/// a request sent without a bearer token was a guest's.
struct MeteredDenial: Equatable {
  let status: Int
  let plan: String?
  let limit: Int?
  let remaining: Int?
  let resetAt: String?
  let feature: MeteredFeature
  let guest: Bool

  static let planHeader = "X-PlantDiseases-Plan"
  static let limitHeader = "X-Quota-Limit"
  static let remainingHeader = "X-Quota-Remaining"
  static let resetHeader = "X-Quota-Reset-At"

  /// Nil unless the answer is a metered refusal. `header` looks a response header up.
  static func read(status: Int, header: (String) -> String?, url: URL?, guest: Bool)
    -> MeteredDenial?
  {
    func text(_ name: String) -> String? {
      guard let value = header(name)?.trimmingCharacters(in: .whitespaces), !value.isEmpty
      else { return nil }
      return value
    }
    let plan = text(planHeader)
    let limit = text(limitHeader).flatMap { Int($0) }
    let remaining = text(remainingHeader).flatMap { Int($0) }
    let reset = text(resetHeader)
    let feature = self.feature(of: url)
    switch status {
    case 402:
      return MeteredDenial(
        status: 402, plan: plan, limit: limit, remaining: remaining, resetAt: reset,
        feature: feature, guest: guest)
    case 429:
      guard plan != nil, limit != nil, remaining != nil, reset != nil else { return nil }
      return MeteredDenial(
        status: 429, plan: plan, limit: limit, remaining: remaining, resetAt: reset,
        feature: feature, guest: guest)
    default:
      return nil
    }
  }

  /// The allowance a request draws on, from its path (and the model family of a scan).
  static func feature(of url: URL?) -> MeteredFeature {
    guard let url else { return .other }
    // Both uploads of a live pass draw on its one unit, the identification too.
    if url.deletingLastPathComponent().lastPathComponent == "live" { return .liveScan }
    switch url.lastPathComponent {
    case "analyze":
      let family = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "family" }?.value
      return family?.lowercased() == "frontier" ? .frontier : .analysis
    case "identify": return .identify
    case "chat": return .chat
    case "care-plan": return .carePlan
    default: return .other
    }
  }

  // MARK: The last refusal, handed from the network layer to the dialog

  private static let lock = NSLock()
  private static var held: (denial: MeteredDenial, at: Date)?

  /// Called by `API.send` for every refused answer.
  static func record(_ denial: MeteredDenial?) {
    guard let denial else { return }
    lock.lock()
    held = (denial, Date())
    lock.unlock()
  }

  /// The refusal recorded in the last minute, once: a second call returns nil.
  static func take(now: Date = Date()) -> MeteredDenial? {
    lock.lock()
    defer { lock.unlock() }
    guard let held, now.timeIntervalSince(held.at) < 60 else { return nil }
    self.held = nil
    return held.denial
  }
}

/// The limit dialog of Android's `MeteredAccessUi`: the feature's icon, a title naming the
/// allowance that ran out, one line on what still works (plus the guest hint), when the
/// allowance comes back, and which buttons it offers. It never shows a "0 left" count.
/// Texts and icons are Android resource names.
struct LimitDialog: Equatable, Identifiable {
  let id = UUID()
  let icon: String
  let title: String
  let message: String
  /// A second sentence after `message`: a guest is told that signing in gives more.
  let hint: String?
  let resetAt: Date?
  /// "See plans" and "Not now"; without it the dialog has only OK.
  let offerPlans: Bool
  /// "Sign in" beside the other buttons.
  let offerSignIn: Bool

  /// The dialog for a refusal. `plansOffered` is Android's `ProUi.ENABLED` (plans are on
  /// screen, though they cannot be bought yet).
  static func make(_ denial: MeteredDenial, plansOffered: Bool = true) -> LimitDialog {
    let plan = denial.plan?.trimmingCharacters(in: .whitespaces).lowercased()
    let pro = plan == "pro"
    let reset = denial.resetAt.flatMap(AccountDate.parse)
    let copy = FeatureCopy.of(denial.feature)
    if denial.status == 402 {
      if plansOffered {
        return LimitDialog(
          icon: "ic_clock",
          title: pro ? "metered_pro_active_unavailable_title" : "metered_pro_required_title",
          message: pro ? "metered_pro_required_active_body" : "metered_pro_required_body",
          hint: nil, resetAt: reset, offerPlans: !pro, offerSignIn: denial.guest)
      }
      return LimitDialog(
        icon: "ic_lock",
        title: denial.feature == .frontier
          ? "metered_unavailable_title_frontier" : "metered_pro_active_unavailable_title",
        message: "metered_unavailable_body", hint: nil, resetAt: nil, offerPlans: false,
        offerSignIn: true)
    }
    let message: String
    if !plansOffered {
      message = copy.body
    } else if pro {
      message = "metered_quota_pro_body"
    } else if plan == "plus" {
      message = "metered_quota_plus_body"
    } else {
      message = "metered_quota_free_body"
    }
    return LimitDialog(
      icon: copy.icon, title: copy.title, message: message,
      hint: denial.guest ? "metered_quota_guest_hint" : nil, resetAt: reset,
      offerPlans: plansOffered && !pro, offerSignIn: denial.guest)
  }

  /// Title, body and icon naming the allowance that ran out (Android `limitCopy`).
  struct FeatureCopy: Equatable {
    let title: String
    let body: String
    let icon: String

    static func of(_ feature: MeteredFeature) -> FeatureCopy {
      switch feature {
      case .analysis:
        return FeatureCopy(
          title: "metered_quota_title_analysis", body: "metered_quota_body_analysis",
          icon: "ic_scan")
      case .frontier:
        return FeatureCopy(
          title: "metered_quota_title_frontier", body: "metered_quota_body_frontier",
          icon: "ic_sparkle")
      case .identify:
        return FeatureCopy(
          title: "metered_quota_title_identify", body: "metered_quota_body_identify",
          icon: "ic_search")
      case .chat:
        return FeatureCopy(
          title: "metered_quota_title_chat", body: "metered_quota_body_chat",
          icon: "ic_doctor_chat")
      case .carePlan:
        return FeatureCopy(
          title: "metered_quota_title_care_plan", body: "metered_quota_body_care_plan",
          icon: "ic_care")
      case .liveScan:
        return FeatureCopy(
          title: "metered_quota_title_live_scan", body: "metered_quota_body_live_scan",
          icon: "ic_live_scan")
      case .other:
        return FeatureCopy(
          title: "metered_quota_title", body: "metered_quota_body", icon: "ic_clock")
      }
    }
  }

  /// Every resource name the dialog can use, for the test that checks them against Android.
  static let resourceNames: [String] = {
    var names = [
      "metered_pro_active_unavailable_title", "metered_pro_required_title",
      "metered_pro_required_active_body", "metered_pro_required_body",
      "metered_unavailable_title_frontier", "metered_unavailable_body",
      "metered_quota_pro_body", "metered_quota_plus_body", "metered_quota_free_body",
      "metered_quota_guest_hint",
    ]
    let features: [MeteredFeature] = [
      .analysis, .frontier, .identify, .chat, .carePlan, .liveScan, .other,
    ]
    for feature in features {
      let copy = FeatureCopy.of(feature)
      names += [copy.title, copy.body]
    }
    return names
  }()
}

/// How long until an allowance comes back, as Android words it in "Resets in %1$s, at %2$s".
enum LimitReset: Equatable {
  /// `metered_duration_soon`
  case soon
  /// `metered_duration_minutes`
  case minutes(Int)
  /// `metered_duration_hours`
  case hours(Int)
  /// `metered_duration_hours_minutes`
  case hoursMinutes(Int, Int)

  static func until(_ reset: Date, now: Date) -> LimitReset {
    let minutes = max(0, Int(reset.timeIntervalSince(now) / 60))
    let hours = minutes / 60
    let rest = minutes % 60
    if minutes < 1 { return .soon }
    if hours == 0 { return .minutes(rest) }
    if rest == 0 { return .hours(hours) }
    return .hoursMinutes(hours, rest)
  }
}
