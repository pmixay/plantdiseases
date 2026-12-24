import PhotosUI
import SwiftUI

/// The Profile tab, in the order of Android's `fragment_profile.xml` (`ProfileFragment`):
/// the header with the edit button of a member, the avatar and name, the account button of
/// a guest, the plans card, the settings card (language and theme), the links to my scans,
/// my achievements, the app guidance and the privacy policy, the statistics of the scans,
/// or the first-scan prompt when there are none, and the version.
struct Profile: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @AppStorage("introSeen") private var introSeen = false
  @State private var account = false
  @State private var plans = false
  @State private var scans = false
  @State private var achievements = false
  @State private var privacy = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        header
        ProfileIdentity(openAccount: { account = true })
          .padding(.top, Space.md)
        if PlanCatalog.offered {
          ProfilePlansCard { plans = true }
            .padding(.top, Space.lg)
        }
        ProfileSettingsCard()
          .padding(.top, Space.md)
        links
        ProfileAquaCard()
          .padding(.top, Space.md)
        ProfileStatsSection()
          .padding(.top, Space.md)
        Text("v" + ProfileStatsSection.version).appFont(.caption).foregroundStyle(ink)
          .padding(Space.sm)
          .frame(maxWidth: .infinity)
          .padding(.top, Space.xl)
      }
      .padding(.horizontal, Space.gutter).padding(.bottom, Space.xl3)
    }
    .tabPage()
    .pageBackground()
    .refreshable {
      await session.loadEntitlements()
      await session.loadAvatar()
    }
    .navigationDestination(isPresented: $account) { AccountManageView() }
    .navigationDestination(isPresented: $plans) { PlansView() }
    .navigationDestination(isPresented: $scans) { MyScansView() }
    .navigationDestination(isPresented: $achievements) { HelperProfileView(token: nil) }
    .navigationDestination(isPresented: $privacy) { PrivacyPolicyView() }
  }

  /// `TextAppearance.App.Toolbar` title alone; a member's edit button sits by the name.
  private var header: some View {
    Text(s.r("tab_profile")).appFont(.toolbar).foregroundStyle(ink)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("profileTitle")
      // PageHeader's row: 40 high, as on the other tabs.
      .frame(minHeight: 40)
  }

  @ViewBuilder private var links: some View {
    Button {
      scans = true
    } label: {
      LinkRow(icon: "ic_gallery", title: s.r("profile_my_scans"), subtitle: s.r("profile_my_scans_subtitle"))
    }
    .buttonStyle(.plain)
    .padding(.top, Space.md)
    .accessibilityIdentifier("profileMyScans")
    Button {
      Task { if await session.requireAccount(.general) { achievements = true } }
    } label: {
      LinkRow(
        icon: "ic_trophy", title: s.r("forum_my_achievements"),
        subtitle: s.r("profile_achievements_subtitle"))
    }
    .buttonStyle(.plain)
    .padding(.top, Space.md)
    .accessibilityIdentifier("profileAchievements")
    Button {
      introSeen = false
      s.tab = 0
    } label: {
      LinkRow(icon: "ic_rotate", title: s.r("replay_guidance_title"))
    }
    .buttonStyle(.plain)
    .padding(.top, Space.md)
    .accessibilityIdentifier("profileReplayGuidance")
    Button {
      privacy = true
    } label: {
      LinkRow(icon: "ic_shield_check", title: s.r("privacy_policy_title"))
    }
    .buttonStyle(.plain)
    .padding(.top, Space.md)
    .accessibilityIdentifier("profilePrivacy")
  }
}

/// The avatar (a member taps it to choose a photo) with the name beside it and, for a
/// member, the edit button right after the name (`btn_edit_profile`, 48pt); while the user
/// is not a member, the button to the account screen below.
private struct ProfileIdentity: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let openAccount: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      HStack(spacing: Space.lg) {
        if session.signedIn {
          AccountAvatarPicker(size: 72)
        } else {
          Avatar(size: 72)
        }
        HStack(spacing: 0) {
          Text(name).appFont(size: TextSize.title, weight: .bold).foregroundStyle(ink)
            .lineLimit(2)
            .accessibilityIdentifier("profileName")
          if session.signedIn {
            Button(action: openAccount) {
              Icon("ic_note_pencil", size: 24, tinted: true).foregroundStyle(ink)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(s.r("account_edit_profile"))
            .accessibilityIdentifier("profileEdit")
          }
        }
        Spacer(minLength: 0)
      }
      if !session.signedIn {
        Button(action: openAccount) {
          ButtonLabel(action, icon: "ic_profile")
        }
        .appButton(.filled, fullWidth: true)
        .frame(minHeight: 56)
        .accessibilityIdentifier("profileSignIn")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var name: String {
    switch session.phase {
    case .member(let profile): return profile.nickname
    case .restoring: return s.r("account_restoring")
    case .unavailable: return s.r("account_temporarily_unavailable")
    case .profileRequired: return s.r("account_finish_profile")
    case .guest, .verification: return s.r("profile_guest_name")
    }
  }

  private var action: String {
    switch session.phase {
    case .profileRequired: return s.r("account_finish_creation")
    case .guest: return s.r("account_sign_in_or_create")
    default: return s.r("account_manage")
    }
  }
}

/// The plans card (`GlassCard.Strong`): the moon in a 48 circle, the title, the plan status
/// or what the plans add, and a chevron to the plans screen.
private struct ProfilePlansCard: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(spacing: Space.md) {
        IconBadge(icon: "ic_moon", size: 48)
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(s.r("pro_title")).appFont(.title).foregroundStyle(ink)
          Text(status).appFont(.body).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_right", size: 24, tinted: true).foregroundStyle(tone("primary"))
      }
      .surfaceCard(strong: true)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("seePlans")
  }

  private var status: String {
    if session.tier == .pro { return s.r("pro_status_active") }
    if session.tier == .plus { return s.r("plan_status_plus_active") }
    if session.phase == .unavailable { return s.r("pro_status_unavailable") }
    if session.signedIn && session.entitlements == nil { return s.r("pro_status_checking") }
    return s.r("pro_profile_body")
  }
}

/// The settings card: the language with its flags and the theme chips. The other Android
/// settings (autosave to the gallery, answer notifications, anonymous telemetry, the
/// community photo of a scan) have nothing to switch on the iPhone yet.
private struct ProfileSettingsCard: View {
  @EnvironmentObject var s: Store
  @AppStorage(ProfileTheme.key) private var theme = ProfileTheme.system.rawValue

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("language")).appFont(.bodyMedium).foregroundStyle(ink)
      SegmentedChoice(
        options: [false, true], selection: $s.russian,
        label: { (russian: Bool) -> String in russian ? "Русский" : "English" },
        icon: { (russian: Bool) -> String? in russian ? "ic_flag_ru" : "ic_flag_us" }
      )
      .padding(.top, Space.sm)
      .accessibilityIdentifier("profileLanguage")
      Hairline().padding(.vertical, Space.lg)
      Text(s.r("theme_setting")).appFont(.bodyMedium).foregroundStyle(ink)
      HStack(spacing: Space.sm) {
        ForEach(ProfileTheme.allCases, id: \.self) { option in
          FilterChip(label(option), selected: theme == option.rawValue, check: false) {
            theme = option.rawValue
            ProfileTheme.apply()
          }
        }
      }
      .padding(.top, Space.sm)
    }
    .surfaceCard()
  }

  private func label(_ option: ProfileTheme) -> String {
    switch option {
    case .light: return s.r("theme_light")
    case .dark: return s.r("theme_dark")
    case .system: return s.r("theme_system")
    }
  }
}

/// The app theme of the Profile settings (Android `ThemePrefs`): light, dark or the system's.
/// It is applied to every window, so no screen has to read it.
enum ProfileTheme: String, CaseIterable {
  case light, dark, system

  static let key = "appTheme"

  static var current: ProfileTheme {
    ProfileTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
  }

  private static var watching: NSObjectProtocol?

  /// Applies the stored theme to the windows on screen now and to every window shown later.
  @MainActor static func start() {
    apply()
    guard watching == nil else { return }
    watching = NotificationCenter.default.addObserver(
      forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
    ) { note in
      let style = current.style
      MainActor.assumeIsolated {
        (note.object as? UIWindow)?.overrideUserInterfaceStyle = style
      }
    }
  }

  @MainActor static func apply() {
    let style = current.style
    for scene in UIApplication.shared.connectedScenes {
      guard let windows = (scene as? UIWindowScene)?.windows else { continue }
      for window in windows { window.overrideUserInterfaceStyle = style }
    }
  }

  private var style: UIUserInterfaceStyle {
    switch self {
    case .light: return .light
    case .dark: return .dark
    case .system: return .unspecified
    }
  }
}

/// The automatic download and the manual controls share one installation; launches and
/// reconnects also replace it with a newer server release.
private struct ProfileAquaCard: View {
  @EnvironmentObject var s: Store

  var body: some View {
    HStack(spacing: Space.md) {
      Icon("ic_offline", size: 32, tinted: true).foregroundStyle(leaf)
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(s.aqua.version.map { "Aqua \($0)" } ?? "Aqua").appFont(.title).foregroundStyle(ink)
        Text(s.aqua.installed ? s.t("Available offline", "Доступно офлайн") : s.t("Offline model", "Офлайн-модель"))
          .appFont(.body).foregroundStyle(ink)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if s.aqua.fetching {
        ProgressView().tint(tone("primary"))
      } else if s.aqua.installed {
        Button(s.t("Remove", "Удалить")) { remove() }
          .appButton(.text)
      } else {
        Button(s.t("Download", "Скачать")) { s.downloadAqua(automatic: false) }
          .appButton(.tonal)
      }
    }
    .surfaceCard()
    .accessibilityIdentifier("profileAqua")
  }

  private func remove() {
    guard !s.demo else { return }
    do {
      try s.aqua.remove { try Aqua.remove() }
    } catch { s.report(error) }
  }
}

/// The statistics card (`stats_layout`); with no scans yet there is nothing here (the
/// first-scan prompt is gone on Android too).
private struct ProfileStatsSection: View {
  @EnvironmentObject var s: Store

  static var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  }

  var body: some View {
    let stats = ProfileStats(scans: s.garden.scans, russian: s.russian)
    if stats.total > 0 {
      ProfileStatsCard(stats: stats)
    }
  }
}

private struct ProfileStatsCard: View {
  @EnvironmentObject var s: Store
  @Environment(\.dynamicTypeSize) private var typeSize
  let stats: ProfileStats

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("stats_section")).appFont(.title).foregroundStyle(ink)
      AdaptiveRow(spacing: Space.lg) {
        ring
        VStack(spacing: Space.sm) {
          StatTile(value: "\(stats.total)", label: s.r("total_scans"), valueTint: tone("primary"))
          StatTile(value: "\(stats.healthy)", label: s.r("healthy_plants"), valueTint: tone("healthy_green"))
          StatTile(value: "\(stats.diseased)", label: s.r("diseased_plants"), valueTint: tone("disease_red"))
        }
      }
      .padding(.top, Space.md)
      Hairline().padding(.vertical, Space.md)
      HStack(alignment: .firstTextBaseline, spacing: Space.md) {
        Text(s.r("most_common_disease")).appFont(.bodySmall).foregroundStyle(ink)
        Text(stats.mostCommon ?? s.r("none_yet")).appFont(size: TextSize.bodySmall, weight: .bold)
          .foregroundStyle(ink)
          .multilineTextAlignment(.trailing)
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      Hairline().padding(.vertical, Space.md)
      Text(s.r("stats_last_7_days")).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
      ProfileWeekChart(week: stats.week)
        .frame(height: 120)
        .padding(.top, Space.sm)
      if !stats.topIssues.isEmpty {
        Text(s.r("stats_top_issues")).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
          .padding(.top, Space.lg)
        VStack(spacing: Space.sm) {
          ForEach(stats.topIssues, id: \.name) { issue in
            ProfileIssueBar(issue: issue, top: stats.topIssues.first?.count ?? 1)
          }
        }
        .padding(.top, Space.sm)
      }
    }
    .surfaceCard()
    .accessibilityIdentifier("profileStats")
  }

  /// The 116 health ring: `healthy_green` on a `divider` track, the rate in the middle.
  private var ring: some View {
    ZStack {
      if !typeSize.isAccessibilitySize {
        Circle().stroke(tone("divider"), lineWidth: 10)
        Circle()
          .trim(from: 0, to: CGFloat(stats.healthRate) / 100)
          .stroke(tone("healthy_green"), style: StrokeStyle(lineWidth: 10, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      VStack(spacing: 0) {
        Text("\(stats.healthRate)%").appFont(size: TextSize.headline, weight: .bold).foregroundStyle(ink)
        Text(s.r("accuracy_rate")).appFont(.caption).foregroundStyle(ink)
          .multilineTextAlignment(.center)
      }
      .padding(Space.md)
    }
    .frame(width: typeSize.isAccessibilitySize ? nil : 116, height: typeSize.isAccessibilitySize ? nil : 116)
    .accessibilityElement(children: .combine)
  }
}

/// The week's scans as `primary` bars with their counts above and the weekday initials
/// below (Android `WeekBarChartView`).
private struct ProfileWeekChart: View {
  @EnvironmentObject var s: Store
  let week: [ProfileStats.Day]

  var body: some View {
    let initials = s.ra("weekday_initials")
    let top = max(1, week.map(\.count).max() ?? 1)
    HStack(alignment: .bottom, spacing: Space.sm) {
      ForEach(Array(week.enumerated()), id: \.offset) { _, day in
        VStack(spacing: Space.xs) {
          Text("\(day.count)").appFont(.caption).foregroundStyle(ink)
          GeometryReader { box in
            VStack(spacing: 0) {
              Spacer(minLength: 0)
              RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(day.count > 0 ? tone("primary") : tone("divider"))
                .frame(height: max(4, box.size.height * CGFloat(day.count) / CGFloat(top)))
            }
          }
          Text(label(initials, day.weekday)).appFont(.caption).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func label(_ initials: [String], _ weekday: Int) -> String {
    let index = weekday - 1
    return initials.indices.contains(index) ? initials[index] : ""
  }
}

/// One frequent issue: its name and count over a `disease_red` bar on its track.
private struct ProfileIssueBar: View {
  let issue: ProfileStats.Issue
  let top: Int

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack {
        Text(issue.name).appFont(.bodySmall).foregroundStyle(ink).lineLimit(1)
        Spacer(minLength: Space.sm)
        Text("\(issue.count)").appFont(size: TextSize.bodySmall, weight: .bold).foregroundStyle(ink)
      }
      GeometryReader { box in
        ZStack(alignment: .leading) {
          Capsule().fill(tone("disease_red_bg"))
          Capsule().fill(tone("disease_red"))
            .frame(width: box.size.width * CGFloat(issue.count) / CGFloat(max(1, top)))
        }
      }
      .frame(height: 8)
    }
    .accessibilityElement(children: .combine)
  }
}
