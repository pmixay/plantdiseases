import SwiftUI
import UIKit

// Pieces shared by the community screens: the shared session state (blocks, drafts),
// navigation routes, Android's forum texts, avatars, pills, the Forum.Action counts,
// photos and the full-screen photo viewer.

extension Store {
  func t(_ phrase: Phrase) -> String { t(phrase.en, phrase.ru) }

  /// "5 min. ago", in the app's language (Android `ForumUi.relativeTime`).
  func ago(_ seconds: Int?) -> String {
    guard let seconds, seconds > 0 else { return "" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.locale = Locale(identifier: locale)
    return formatter.localizedString(
      for: Date(timeIntervalSince1970: TimeInterval(seconds)), relativeTo: Date())
  }

  /// A date and time from epoch seconds, in the app's language.
  func moment(_ seconds: Int?) -> String? {
    guard let seconds else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: locale)
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
  }
}

// MARK: Android's forum texts

extension Store {
  /// A condition's name (Android `ForumUi.conditionLabel`): the disease names are
  /// `DiseaseLabels`, the two feedback-only labels are strings.
  func forumCondition(_ key: String?) -> String {
    guard let key, !key.isEmpty else { return "" }
    switch key {
    case "other": return r("forum_label_other")
    case "is_a_plant": return r("forum_label_is_a_plant")
    default: return t(ForumLabels.condition(key))
    }
  }

  /// `ForumUi.kindLabel`.
  func forumKind(_ kind: String?) -> String {
    switch kind {
    case "scan": return r("forum_kind_scan")
    case "recovery": return r("forum_kind_recovery")
    case "tip": return r("forum_kind_tip")
    default: return r("forum_kind_question")
    }
  }

  /// `ForumUi.postTitle`: the title, or for a scan without one "Is the AI right?...".
  func forumTitle(_ post: ForumPost) -> String {
    switch ForumLabels.titleSource(post) {
    case .text(let title): return title
    case .scanFallback(let disease): return r("forum_scan_title_fallback", forumCondition(disease))
    case .kind(let kind): return forumKind(kind)
    }
  }

  /// "PlantVision: Leaf Spot, 82%" (`forum_ai_summary`).
  func forumVerdict(_ ai: ForumAIVerdict?) -> String? {
    guard let verdict = ForumLabels.verdict(ai) else { return nil }
    return r("forum_ai_summary", forumCondition(verdict.disease), verdict.percent)
  }

  /// `ForumUi.spaceName`: the server's name in the app's language.
  func forumSpace(_ slug: String?, _ spaces: [ForumSpace]) -> String {
    t(ForumLabels.space(slug, in: spaces))
  }

  /// "Tip, Pests, 5 days ago": questions are the default kind and are not named
  /// (`ForumViews.meta`).
  func forumMeta(_ post: ForumPost, _ spaces: [ForumSpace]) -> String {
    var parts = [String]()
    if post.postKind != "question" { parts.append(forumKind(post.kind)) }
    parts.append(forumSpace(post.space, spaces))
    let time = ago(post.created_at)
    if !time.isEmpty { parts.append(time) }
    return parts.joined(separator: ", ")
  }

  /// The nickname, or Android's "Plant grower" when it is blank.
  func forumNickname(_ author: ForumAuthor?) -> String {
    let nick = (author?.nickname ?? "").trimmingCharacters(in: .whitespaces)
    return nick.isEmpty ? r("community_anonymous_author") : nick
  }

  /// `ForumUi.errorMessage`: Android's sentence for a failed community call.
  func forumError(_ refusal: ForumRefusal) -> String {
    switch refusal.key {
    case .generic: return r("forum_error_generic")
    case .offline: return r("forum_error_offline")
    case .signIn: return r("community_sign_in_required")
    case .muted: return r("forum_error_muted")
    case .banned: return r("forum_error_banned")
    case .levelRequired: return r("forum_error_level_required")
    case .links: return r("forum_error_links")
    case .blockedTerms: return r("forum_error_blocked_terms")
    case .image: return r("forum_error_image")
    case .quota: return r("forum_error_quota")
    case .locked: return r("forum_error_locked")
    case .notFound: return r("forum_error_not_found")
    case .blocked: return r("forum_error_blocked")
    case .selfAction: return r("forum_error_self")
    case .titleRequired: return r("forum_error_title_required")
    case .bodyRequired: return r("forum_error_body_required")
    case .scanPosted: return r("forum_error_scan_posted")
    case .scan: return r("forum_error_scan")
    case .accountDeleted: return r("forum_error_account_deleted")
    case .forbidden: return r("forum_error_forbidden")
    case .rolesUnavailable: return r("forum_error_roles_unavailable")
    case .alreadyAppealed: return r("forum_error_already_appealed")
    case .sameModerator: return r("forum_error_same_moderator")
    }
  }

  /// `ForumUi.REPORT_REASONS`.
  func forumReportReason(_ reason: ReportReason) -> String {
    switch reason {
    case .spam: return r("forum_report_spam")
    case .harassment: return r("forum_report_harassment")
    case .violence: return r("forum_report_violence")
    case .sexual: return r("forum_report_sexual")
    case .dangerous: return r("forum_report_dangerous")
    case .privacy: return r("forum_report_privacy")
    case .other: return r("forum_report_other")
    }
  }
}

/// Authors blocked on this phone during this run. Their posts and answers leave every
/// list at once; the server filters them from then on.
@MainActor
final class CommunityBlocklist: ObservableObject {
  static let shared = CommunityBlocklist()
  @Published private(set) var authors = Set<String>()
  private var byBlock = [String: String]()

  func add(author: String?, block: String?) {
    guard let author, !author.isEmpty else { return }
    authors.insert(author)
    if let block { byBlock[block] = author }
  }

  func remove(block: String) {
    if let author = byBlock.removeValue(forKey: block) { authors.remove(author) }
  }
}

/// Unsent posts and answers. They live for the app's run, so leaving a screen and coming
/// back finds the text and photos where they were.
@MainActor
final class ForumDrafts {
  static let shared = ForumDrafts()
  var posts = [String: ForumDraft]()
  var answers = [String: AnswerDraft]()
  /// Uploaded photos by media id, for the previews.
  var previews = [String: Data]()
}

/// Every screen a community view can push.
enum ForumRoute: Hashable {
  case post(String)
  case helper(String)
  case achievements
  case activity
  /// A moderator's decision, opened in place in the notification centre.
  case decision(String)
  case blocks
  case map
  case moderation
}

struct ForumDestinations: ViewModifier {
  func body(content: Content) -> some View {
    content.navigationDestination(for: ForumRoute.self) { route in
      ForumRouteView(route: route)
    }
  }
}

extension View {
  /// Registers the community screens on the enclosing `NavigationStack`.
  func forumDestinations() -> some View { modifier(ForumDestinations()) }
}

struct ForumRouteView: View {
  let route: ForumRoute
  var body: some View {
    switch route {
    case .post(let id): ForumThreadView(postID: id)
    case .helper(let token): HelperProfileView(token: token)
    case .achievements: HelperProfileView(token: nil)
    case .activity: ForumActivityView()
    case .decision(let id): NotificationsView(decision: id)
    case .blocks: BlockedAuthorsView()
    case .map: CommunityMapView()
    case .moderation: ModerationQueueView()
    }
  }
}

// MARK: avatars and pills

/// A member's avatar (`Forum.Avatar`, `ForumViews.bindAvatar`): two-letter initials in
/// white on a colour derived from the nickname, with the profile photo over it when the
/// author shows one. PlantVision's is `ic_sparkle` on a `primary` circle.
struct ForumAvatar: View {
  let author: ForumAuthor?
  var size: CGFloat = 32
  var ai = false

  private var name: String { author?.nickname ?? "" }

  var body: some View {
    ZStack {
      if ai {
        Circle().fill(tone("primary"))
        Icon("ic_sparkle", size: size - 10).foregroundStyle(tone("on_primary"))
      } else {
        Circle().fill(ForumAvatar.color(name))
        Text(ForumMonogram.text(name))
          .appFont(size: size <= 26 ? 10 : 12, weight: .medium)
          .foregroundStyle(tone("forum_on_photo"))
          .lineLimit(1)
        if let url = CommunityAPI.avatarURL(author) {
          AsyncImage(url: url) { phase in
            if let image = phase.image { image.filledPhoto() } else { Color.clear }
          }
          .clipShape(Circle())
        }
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }

  /// `Avatars.colorFor`: Android's fixed palette, which has no names in colors.xml.
  static func color(_ seed: String) -> Color {
    let hex = ForumMonogram.palette[ForumMonogram.colorIndex(seed)]
    return Color(
      red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255)
  }
}

/// A post's state as Android's `Forum.Pill` (`ForumViews.Status`).
struct ForumStatusPill: View {
  @EnvironmentObject var s: Store
  let status: ForumLabels.Status

  var body: some View {
    switch status {
    case .solved: StatusPill(s.r("forum_badge_solved"), icon: "ic_check", status: .healthy)
    case .urgent: StatusPill(s.r("forum_badge_urgent"), icon: "ic_clock", status: .disease)
    case .unanswered: StatusPill(s.r("forum_badge_unanswered"), status: .warning)
    case .pinned: StatusPill(s.r("forum_badge_pinned"), icon: "ic_pin", status: .brand)
    case .locked: StatusPill(s.r("forum_badge_locked"), icon: "ic_lock", status: .plain)
    case .hidden: StatusPill(s.r("forum_badge_hidden"), status: .warning)
    }
  }
}

/// A tinted pill with a 14pt icon (`Forum.Pill` with `backgroundTint`): the species and
/// condition tags of a thread, the diagnosis of an answer.
struct ForumTagPill: View {
  let text: String
  let icon: String
  var ink: Color = tone("on_surface")
  var iconTint: Color = tone("on_surface_secondary")
  var fill: Color = tone("surface_container")
  var italic = false

  var body: some View {
    HStack(spacing: Space.xs) {
      Icon(icon, size: 14).foregroundStyle(iconTint)
      Text(text).appFont(size: TextSize.caption, weight: .medium).italic(italic)
        .foregroundStyle(ink).lineLimit(1)
    }
    .padding(.leading, Space.sm).padding(.trailing, 10).padding(.vertical, 3)
    .background(fill, in: Capsule())
  }
}

/// Android's `Forum.Action`: an icon and a count with a 44pt touch target.
/// Only the icon changes tint for guests.
struct ForumActionLabel: View {
  let icon: String
  let text: String
  var iconTint: Color = tone("on_surface_secondary")
  var textTint: Color = tone("on_surface")

  var body: some View {
    HStack(spacing: Space.xs) {
      Icon(icon, size: 20).foregroundStyle(iconTint)
      if !text.isEmpty {
        Text(text).appFont(.bodySmall).foregroundStyle(textTint)
      }
    }
    .padding(.leading, Space.xs).padding(.trailing, Space.sm)
    .frame(minWidth: 44, minHeight: 44)
    .contentShape(Rectangle())
  }
}

/// The tonal button of a card or a thread header (`TonalButton.Icon`, 13pt,
/// a 16pt icon): Help on a feed card, Edit on one's own post.
struct ForumTonalButton: View {
  let text: String
  let icon: String
  var locked = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.sm) {
        Icon(icon, size: 16).foregroundStyle(locked ? tone("guest_locked") : ink)
        Text(text).appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink)
      }
      .padding(.horizontal, 14)
      .frame(minHeight: 44)
      .background(tone("primary_light"), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }
}

/// A choice chip of the filter sheet and the composer (`Widget.Material3.Chip.Filter`
/// with `checkedIconEnabled=false`): `primary_light` and `primary` text when chosen,
/// `surface` with the `forum_card_stroke` outline when not (`chip_bg_color`,
/// `forum_chip_stroke`, `forum_chip_text`). The icon, when there is one, is `primary`.
struct ForumChoiceChip<Leading: View>: View {
  let text: String
  let selected: Bool
  let leading: Leading
  let action: () -> Void

  init(
    _ text: String, selected: Bool, @ViewBuilder leading: () -> Leading,
    action: @escaping () -> Void
  ) {
    self.text = text
    self.selected = selected
    self.leading = leading()
    self.action = action
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
    Button(action: action) {
      HStack(spacing: Space.sm) {
        leading.foregroundStyle(tone("primary"))
        Text(text).appFont(.bodyMedium)
          .foregroundStyle(selected ? tone("primary") : tone("on_surface"))
      }
      .padding(.horizontal, Space.md)
      .frame(minHeight: 44)
      .background(selected ? tone("primary_light") : tone("surface"), in: shape)
      .overlay(
        shape.strokeBorder(
          selected ? Color.clear : tone("forum_card_stroke"), lineWidth: Stroke.hairline)
      )
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

extension ForumChoiceChip where Leading == EmptyView {
  init(_ text: String, selected: Bool, action: @escaping () -> Void) {
    self.init(text, selected: selected, leading: { EmptyView() }, action: action)
  }
}

/// `ForumUi.spaceIcon` at chip size: the space's own icon from Android, tinted.
struct ForumSpaceIcon: View {
  let icon: String?
  var size: CGFloat = 18

  var body: some View {
    switch icon {
    case "bug": Icon("ic_pest", size: size)
    case "spores": Icon("ic_disease_powdery_mildew", size: size, tinted: true)
    case "flower": Icon("ic_healthy", size: size)
    case "sprout", "succulent", "fern", "palm": Icon("ic_garden", size: size)
    default: Icon("ic_leaf", size: size)
    }
  }
}

// MARK: photos

/// A forum photo (`ShapeAppearance.App.ForumPhoto`): 12 corners on `surface_container`.
struct ForumPhoto: View {
  let url: URL?

  var body: some View {
    RemotePhoto(url: url, corner: Radius.small)
      .background(
        tone("surface_container"),
        in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
  }
}

/// The photos of a post or an answer (`PostThreadAdapter.bindPhotos`, `bindMedia`). A
/// post's single photo fills the width at 240; several scroll sideways at 200, each as
/// wide as its shape allows; an answer's are 88 squares. A tap opens the viewer.
struct ForumPhotoStrip: View {
  @EnvironmentObject var s: Store
  let media: [ForumMedia]
  var height: CGFloat = 200
  var square = false
  @State private var opened: PhotoIndex?

  var body: some View {
    Group {
      if media.count == 1 && !square, let item = media.first {
        photo(item, index: 0).frame(maxWidth: .infinity).frame(height: 240)
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.sm) {
            ForEach(Array(media.enumerated()), id: \.element.media_id) { index, item in
              photo(item, index: index)
                .frame(width: square ? height : width(item), height: height)
            }
          }
        }
      }
    }
    .fullScreenCover(item: $opened) { start in
      CommunityPhotoViewer(urls: media.map { CommunityAPI.mediaURL($0.media_id) }, start: start.id)
    }
  }

  private func photo(_ item: ForumMedia, index: Int) -> some View {
    Button {
      opened = PhotoIndex(id: index)
    } label: {
      ForumPhoto(url: CommunityAPI.mediaURL(item.media_id))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(s.r("forum_photo_description")))
  }

  private func width(_ item: ForumMedia) -> CGFloat {
    let w = CGFloat(item.width ?? 4)
    let h = CGFloat(max(1, item.height ?? 3))
    let ratio = (item.width ?? 0) > 0 && (item.height ?? 0) > 0 ? w / h : 4.0 / 3.0
    return min(max(height * ratio, height / 2), height * 2)
  }
}

struct PhotoIndex: Identifiable {
  let id: Int
}

/// Full-screen photos: swipe between them, pinch or double-tap to zoom.
struct CommunityPhotoViewer: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let urls: [URL]
  @State var start: Int

  init(urls: [URL], start: Int) {
    self.urls = urls
    _start = State(initialValue: start)
  }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Color.black.ignoresSafeArea()
      TabView(selection: $start) {
        ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
          ZoomablePhoto(url: url).tag(index)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .automatic : .never))
      Button {
        dismiss()
      } label: {
        Icon("ic_close", size: 22).foregroundStyle(tone("forum_on_photo")).frame(width: 32, height: 32)
      }
      .glassButton()
      .buttonBorderShape(.circle)
      .padding()
      .accessibilityLabel(Text(s.r("close")))
    }
  }
}

struct ZoomablePhoto: View {
  @EnvironmentObject var s: Store
  @State private var retry = 0
  let url: URL
  @State private var scale: CGFloat = 1
  @State private var base: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var dragged: CGSize = .zero

  var body: some View {
    AsyncImage(url: url) { phase in
      if let image = phase.image {
        image.resizable().scaledToFit()
          .accessibilityLabel(Text(s.r("forum_photo_description")))
      } else if phase.error != nil {
        ErrorNotice(text: s.r("image_load_error")) { retry += 1 }.padding(Space.lg)
      } else {
        ProgressView().tint(tone("forum_on_photo"))
      }
    }
    .id(retry)
    .scaleEffect(scale)
    .offset(offset)
    .gesture(zoom)
    .simultaneousGesture(pan)
    .onTapGesture(count: 2) {
      withAnimation {
        if scale > 1 { reset() } else { scale = 2.5; base = 2.5 }
      }
    }
  }

  private var zoom: some Gesture {
    MagnifyGesture()
      .onChanged { value in scale = min(5, max(1, base * value.magnification)) }
      .onEnded { _ in
        base = scale
        if scale <= 1 { withAnimation { reset() } }
      }
  }

  private var pan: some Gesture {
    DragGesture()
      .onChanged { value in
        guard scale > 1 else { return }
        offset = CGSize(
          width: dragged.width + value.translation.width,
          height: dragged.height + value.translation.height)
      }
      .onEnded { _ in dragged = offset }
  }

  private func reset() {
    scale = 1
    base = 1
    offset = .zero
    dragged = .zero
  }
}

/// Photos picked for a post or an answer: re-encoded without metadata, at most 1600 px.
enum ForumPhotoPrep {
  static func prepare(_ data: Data) -> Data? {
    guard let image = UIImage(data: data) else { return nil }
    let size = image.size
    guard size.width >= 32, size.height >= 32 else { return nil }
    let ratio = min(1, 1600 / max(size.width, size.height))
    let target = CGSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let clean = UIGraphicsImageRenderer(size: target, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: target))
    }
    return clean.jpegData(compressionQuality: 0.85)
  }
}

/// A label whose icon takes the brand tint while the text stays in the label colour.
struct TintedIconLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 6) {
      configuration.icon.foregroundStyle(leaf)
      configuration.title
    }
  }
}
