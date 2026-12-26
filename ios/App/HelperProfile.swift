import SwiftUI

// A member's level, helper stats and achievements (Android's `HelperProfileActivity`,
// `activity_helper_profile`, `item_achievement`). On the member's own profile it also
// shows the discount their achievements earned, only once plans can be bought.

/// `token` nil shows the signed-in member's own profile (`/me/achievements`).
struct HelperProfileView: View {
  @EnvironmentObject var s: Store
  let token: String?
  @State private var profile: HelperProfile?
  @State private var failure: String?
  @State private var explaining: AchievementProgress?
  /// A stat tile was tapped: the dialog says what each count counts.
  @State private var explainingCounts = false

  var body: some View {
    ZStack {
      if let profile {
        ScrollView { content(profile).padding(Space.lg) }
      } else if let failure {
        Text(failure).appFont(.body).foregroundStyle(ink)
          .multilineTextAlignment(.center)
          .padding(Space.xl)
      } else {
        ProgressView().tint(tone("primary"))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .pageTitle(s.r("forum_helper_profile"))
    .task { await load() }
    .alert(
      explaining.map { title($0) } ?? "",
      isPresented: Binding(get: { explaining != nil }, set: { if !$0 { explaining = nil } }),
      presenting: explaining
    ) { _ in
      Button(s.r("forum_close"), role: .cancel) {}
    } message: { item in
      Text(explanation(item))
    }
  }

  private func content(_ profile: HelperProfile) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      header(profile).padding(Space.xl)
      if PlanCatalog.offered, let discount = profile.discount, PlanCatalog.bundled?.paymentsOpen == true {
        discountCard(discount).padding(.top, Space.md)
      }
      Text(s.r("forum_achievements_title", profile.earned ?? 0, profile.total ?? 0))
        .appFont(.title).foregroundStyle(ink)
        .padding(.top, Space.xl)
        .accessibilityAddTraits(.isHeader)
      LazyVGrid(
        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
        spacing: 10
      ) {
        ForEach(profile.achievements ?? []) { item in
          Button {
            explaining = item
          } label: {
            HelperAchievementCard(item: item)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.top, Space.xs + 5)
    }
  }

  // MARK: header

  private func nickname(_ profile: HelperProfile) -> String {
    let nick = (profile.nickname ?? "").trimmingCharacters(in: .whitespaces)
    return nick.isEmpty ? s.r("community_anonymous_author") : nick
  }

  private func header(_ profile: HelperProfile) -> some View {
    let level = profile.level ?? 1
    let name = nickname(profile)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Space.lg) {
        ForumAvatar(
          author: ForumAuthor(
            nickname: name, author_token: profile.author_token,
            avatar_version: profile.avatar_version),
          size: 64)
        VStack(alignment: .leading, spacing: 6) {
          Text(name).appFont(.headline).foregroundStyle(ink).lineLimit(1)
          HStack(spacing: 6) {
            Icon("ic_leaf", size: 16).foregroundStyle(tone("primary"))
            Text(s.r("forum_level_line", levelName(level), level))
              .appFont(size: TextSize.caption, weight: .medium).foregroundStyle(ink)
          }
          .padding(.horizontal, 10).padding(.vertical, Space.xs)
          .background(tone("primary_light"), in: Capsule())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HelperBar(percent: HelperProgress.levelPercent(leaves: profile.leaves ?? 0, next: profile.next_level_leaves),
        thickness: 8, fill: tone("primary"), track: tone("primary_light"))
        .padding(.top, Space.xl)
      Text(nextLevel(profile)).appFont(.caption).foregroundStyle(ink).lineLimit(2)
        .padding(.top, 6)
      HStack(spacing: Space.sm) {
        stat(s.r("forum_stat_accepted", profile.stats?.accepted_answers ?? 0))
          .accessibilityIdentifier("helperStatAccepted")
        stat(s.r("forum_stat_saved", profile.stats?.plants_saved ?? 0))
          .accessibilityIdentifier("helperStatSaved")
        stat(s.r("forum_stat_taught", profile.stats?.labels_taught ?? 0))
          .accessibilityIdentifier("helperStatTaught")
      }
      .padding(.top, Space.lg)
      .alert("", isPresented: $explainingCounts) {
        Button(s.t("OK", "ОК"), role: .cancel) {}
      } message: {
        Text(s.r("helper_counts"))
      }
    }
  }

  /// "Leaves: 420, 580 leaves to Botanist", or the highest level.
  private func nextLevel(_ profile: HelperProfile) -> String {
    let leaves = profile.leaves ?? 0
    let count = s.r("forum_leaves_count", leaves)
    guard let next = profile.next_level_leaves else {
      return s.r("forum_two_parts", count, s.r("forum_level_max"))
    }
    let to = s.r("forum_level_next", next - leaves, levelName((profile.level ?? 1) + 1))
    return s.r("forum_two_parts", count, to)
  }

  /// `Forum.StatTile`: "12\nAccepted answers" with the number large and bold, on
  /// `bg_stat_pill`. A tap explains what the three counts count (`helper_counts`).
  private func stat(_ text: String) -> some View {
    let parts = text.split(separator: "\n", maxSplits: 1).map(String.init)
    let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    return Button {
      explainingCounts = true
    } label: {
      VStack(spacing: 2) {
        Text(parts.first ?? "").appFont(size: 20, weight: .bold).foregroundStyle(ink)
        if parts.count > 1 {
          Text(parts[1]).appFont(.caption).foregroundStyle(ink).multilineTextAlignment(.center)
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, Space.xs).padding(.vertical, 10)
      .background(tone("surface_variant"), in: shape)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }

  private func levelName(_ level: Int) -> String {
    switch level {
    case 2: return s.r("forum_level_sprout")
    case 3: return s.r("forum_level_gardener")
    case 4: return s.r("forum_level_botanist")
    case 5: return s.r("forum_level_plant_doctor")
    default: return s.r("forum_level_seedling")
    }
  }

  // MARK: discount

  /// `card_discount`: an `App.GlassCard` on `warning_amber_bg` with `ic_trophy`.
  private func discountCard(_ discount: AchievementDiscount) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Space.sm) {
        Icon("ic_trophy", size: 22).foregroundStyle(tone("warning_amber"))
        Text(s.r("forum_discount_title", discount.percent ?? 0))
          .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
      }
      HelperBar(
        percent: (discount.percent ?? 0) * 100 / max(1, discount.cap ?? 40),
        thickness: 4, fill: tone("warning_amber"), track: tone("surface_container"))
        .padding(.top, Space.sm)
      Text(discountDetail(discount)).appFont(.caption).foregroundStyle(ink).lineLimit(3)
        .padding(.top, Space.xs)
    }
    .card(tone("warning_amber_bg"))
  }

  private func discountDetail(_ discount: AchievementDiscount) -> String {
    switch HelperProgress.discountLine(discount) {
    case .frozen: return s.r("forum_discount_frozen")
    case .waiting(let unlocks):
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: s.locale)
      formatter.dateStyle = .medium
      return s.r(
        "forum_discount_waiting",
        formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unlocks))))
    case .maximum(let cap): return s.r("forum_discount_max", cap)
    case .detail(let count, let per, let more, let cap):
      return s.r("forum_discount_detail", count, per, more, cap)
    }
  }

  // MARK: explaining an achievement

  private func title(_ item: AchievementProgress) -> String {
    HelperAchievementText.title(item.key, s)
  }

  private func explanation(_ item: AchievementProgress) -> String {
    let tiers = (item.tiers ?? []).map { tier -> String in
      tier.awarded_at != nil
        ? s.r("forum_achievement_tier_earned", tier.tier, tier.threshold)
        : s.r("forum_achievement_tier_locked", tier.tier, tier.threshold)
    }
    return HelperAchievementText.detail(item.key, s) + "\n\n" + tiers.joined(separator: "\n")
  }

  private func load() async {
    guard !s.demo else {
      failure = s.r("forum_error_offline")
      return
    }
    do {
      if let token {
        profile = try await API.fetch(CommunityAPI.helper(token))
      } else {
        profile = try await API.fetch(CommunityAPI.myAchievements())
      }
      failure = nil
    } catch {
      if !CommunityFeedModel.cancelled(error) { failure = s.moderationErrorText(error) }
    }
  }
}

/// Android's `LinearProgressIndicator` of the profile: a rounded bar on its track.
struct HelperBar: View {
  let percent: Int
  let thickness: CGFloat
  let fill: Color
  let track: Color

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(track)
        Capsule().fill(fill)
          .frame(width: proxy.size.width * CGFloat(min(100, max(0, percent))) / 100)
      }
    }
    .frame(height: thickness)
    .accessibilityElement()
    .accessibilityValue(Text("\(percent)%"))
  }
}

/// One achievement (`item_achievement`): the badge on its tinted disc, the tier pill when
/// there are several tiers, the title, a progress bar toward the next tier and its count.
/// Gold when complete, green once earned, the page ink on `surface_container` while locked.
struct HelperAchievementCard: View {
  @EnvironmentObject var s: Store
  let item: AchievementProgress

  private var badge: HelperProgress.Badge { HelperProgress.badge(item) }

  private var accent: Color {
    switch badge {
    case .complete: return tone("warning_amber")
    case .earned: return tone("primary")
    case .locked: return tone("on_surface")
    }
  }

  private var fill: Color {
    switch badge {
    case .complete: return tone("warning_amber_bg")
    case .earned: return tone("primary_light")
    case .locked: return tone("surface_container")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center) {
        HelperAchievementIcon(key: item.key)
          .foregroundStyle(accent)
          .frame(width: 44, height: 44)
          .background(Circle().fill(fill))
        Spacer(minLength: 0)
        if HelperProgress.showsTierPill(item) {
          Text(s.r("forum_achievement_progress", item.earned_tiers ?? 0, (item.tiers ?? []).count))
            .appFont(size: TextSize.caption, weight: .medium).foregroundStyle(accent)
            .padding(.leading, Space.sm).padding(.trailing, 10).padding(.vertical, 3)
            .background(fill, in: Capsule())
        }
      }
      Text(HelperAchievementText.title(item.key, s))
        .appFont(.bodyMedium).foregroundStyle(ink).lineLimit(2)
        .padding(.top, 10)
      Spacer(minLength: 0)
      HelperBar(percent: HelperProgress.percent(item), thickness: 5, fill: accent, track: tone("surface_container"))
        .padding(.top, 10)
      Text(progressText).appFont(.caption).foregroundStyle(ink).lineLimit(1)
        .padding(.top, 6)
    }
    .padding(14)
    .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
    .background(tone("surface_container_low"), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(tone("forum_card_stroke"), lineWidth: Stroke.hairline)
    )
    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .accessibilityElement(children: .combine)
  }

  private var progressText: String {
    guard let counts = HelperProgress.counts(item) else { return s.r("forum_achievement_complete") }
    return s.r("forum_achievement_progress", counts.value, counts.threshold)
  }
}

/// The badge of an achievement (`ForumUi.achievementIcon`), 22 inside its 44 disc.
struct HelperAchievementIcon: View {
  let key: String

  var body: some View {
    switch key {
    case "first_aid": Icon("ic_first_aid", size: 22)
    case "lifeline": Icon("ic_clock", size: 22)
    case "rescue_ranger": Icon("ic_healthy", size: 22)
    case "pest_control": Icon("ic_pest", size: 22)
    case "fungus_detective": Icon("ic_disease_powdery_mildew", size: 22, tinted: true)
    case "water_whisperer": Icon("ic_watering", size: 22)
    case "nutrient_nerd": Icon("ic_fertilize", size: 22)
    case "virus_hunter": Icon("ic_disease_viral", size: 22, tinted: true)
    case "model_teacher": Icon("ic_sparkle", size: 22)
    case "bilingual": Icon("ic_translate", size: 22)
    case "welcome_wagon": Icon("ic_community", size: 22)
    case "good_question": Icon("ic_question", size: 22)
    case "closing_the_loop": Icon("ic_check", size: 22)
    case "photo_journal": Icon("ic_gallery", size: 22)
    default: Icon("ic_trophy", size: 22)
    }
  }
}

/// The title and description of an achievement (`ForumUi.achievementTitle`,
/// `achievementDescription`).
enum HelperAchievementText {
  @MainActor
  static func title(_ key: String, _ s: Store) -> String {
    switch key {
    case "first_aid": return s.r("ach_first_aid")
    case "lifeline": return s.r("ach_lifeline")
    case "rescue_ranger": return s.r("ach_rescue_ranger")
    case "pest_control": return s.r("ach_pest_control")
    case "fungus_detective": return s.r("ach_fungus_detective")
    case "water_whisperer": return s.r("ach_water_whisperer")
    case "nutrient_nerd": return s.r("ach_nutrient_nerd")
    case "virus_hunter": return s.r("ach_virus_hunter")
    case "model_teacher": return s.r("ach_model_teacher")
    case "bilingual": return s.r("ach_bilingual")
    case "welcome_wagon": return s.r("ach_welcome_wagon")
    case "good_question": return s.r("ach_good_question")
    case "closing_the_loop": return s.r("ach_closing_the_loop")
    case "photo_journal": return s.r("ach_photo_journal")
    default: return s.r("ach_unknown")
    }
  }

  @MainActor
  static func detail(_ key: String, _ s: Store) -> String {
    switch key {
    case "first_aid": return s.r("ach_first_aid_desc")
    case "lifeline": return s.r("ach_lifeline_desc")
    case "rescue_ranger": return s.r("ach_rescue_ranger_desc")
    case "pest_control": return s.r("ach_pest_control_desc")
    case "fungus_detective": return s.r("ach_fungus_detective_desc")
    case "water_whisperer": return s.r("ach_water_whisperer_desc")
    case "nutrient_nerd": return s.r("ach_nutrient_nerd_desc")
    case "virus_hunter": return s.r("ach_virus_hunter_desc")
    case "model_teacher": return s.r("ach_model_teacher_desc")
    case "bilingual": return s.r("ach_bilingual_desc")
    case "welcome_wagon": return s.r("ach_welcome_wagon_desc")
    case "good_question": return s.r("ach_good_question_desc")
    case "closing_the_loop": return s.r("ach_closing_the_loop_desc")
    case "photo_journal": return s.r("ach_photo_journal_desc")
    default: return s.r("ach_unknown")
    }
  }
}
