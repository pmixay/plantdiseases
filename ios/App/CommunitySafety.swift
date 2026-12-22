import SwiftUI

// The community's safety tools and the member's activity: the rules dialog with blocked
// authors and the moderation contact, leaving the community (Android's
// `ScanCommunitySafety`), the blocked-authors list, and the answers to the member's posts.

extension Store {
  var moderationAddress: String {
    r("community_moderation_url").replacingOccurrences(of: "mailto:", with: "")
  }

  /// Android's `ForumUi.errorMessage`: one sentence for any failure of a community call.
  func moderationErrorText(_ error: Error) -> String {
    if error is URLError { return r("forum_error_offline") }
    guard let api = error as? APIError else { return r("forum_error_generic") }
    switch api {
    case .signInRequired: return r("community_sign_in_required")
    case .quota: return r("forum_error_quota")
    case .server(_, let code): return moderationErrorText(code: code)
    default: return r("forum_error_generic")
    }
  }

  private func moderationErrorText(code: String?) -> String {
    switch code {
    case "muted": return r("forum_error_muted")
    case "banned": return r("forum_error_banned")
    case "level_required": return r("forum_error_level_required")
    case "links_not_allowed_yet": return r("forum_error_links")
    case "blocked_terms": return r("forum_error_blocked_terms")
    case "image_not_allowed", "invalid_image": return r("forum_error_image")
    case "daily_quota_reached", "report_limit": return r("forum_error_quota")
    case "post_locked": return r("forum_error_locked")
    case "post_not_found", "answer_not_found": return r("forum_error_not_found")
    case "blocked_interaction": return r("forum_error_blocked")
    case "self_like", "self_reaction", "self_accept", "self_target": return r("forum_error_self")
    case "title_required": return r("forum_error_title_required")
    case "body_required", "body_or_photo_required": return r("forum_error_body_required")
    case "scan_already_posted": return r("forum_error_scan_posted")
    case "scan_unknown", "scan_image_mismatch", "scan_taken", "scan_photo_required":
      return r("forum_error_scan")
    case "account_deleted": return r("forum_error_account_deleted")
    case "forbidden", "admin_required", "global_moderator_required":
      return r("forum_error_forbidden")
    case "roles_unavailable": return r("forum_error_roles_unavailable")
    case "already_appealed": return r("forum_error_already_appealed")
    case "same_moderator": return r("forum_error_same_moderator")
    default: return r("forum_error_generic")
    }
  }
}

// MARK: rules, blocked authors, leaving

/// The safety dialogs of the community map: the rules (Close, Blocked authors, Contact
/// moderation), the blocked authors as a list to pick from, the unblock confirmation, and
/// leaving the community. `changed` runs after an unblock or after leaving.
struct ShareSafetyDialogs: ViewModifier {
  @EnvironmentObject private var s: Store
  @EnvironmentObject private var session: Session
  @Environment(\.openURL) private var openURL
  @ObservedObject private var membership = ShareMembership.shared
  @Binding var rules: Bool
  @Binding var leaving: Bool
  @Binding var note: String?
  let changed: () -> Void
  @State private var blocks = [CommunityBlock]()
  @State private var picking = false
  @State private var unblocking: CommunityBlock?

  init(rules: Binding<Bool>, leaving: Binding<Bool>, note: Binding<String?>, changed: @escaping () -> Void) {
    _rules = rules
    _leaving = leaving
    _note = note
    self.changed = changed
  }

  func body(content: Content) -> some View {
    content
      .alert(s.r("community_rules_title"), isPresented: $rules) {
        Button(s.r("community_contact_moderation")) { contact() }
        Button(s.r("community_manage_blocks")) { Task { await showBlocks() } }
        Button(s.r("close"), role: .cancel) {}
      } message: {
        Text(s.r("community_rules_body"))
      }
      .confirmationDialog(
        s.r("community_manage_blocks"), isPresented: $picking, titleVisibility: .visible
      ) {
        ForEach(blocks) { block in
          Button(label(block)) { unblocking = block }
        }
        Button(s.r("close"), role: .cancel) {}
      }
      .alert(
        unblocking.map { s.r("community_unblock_title", label($0)) } ?? "",
        isPresented: Binding(get: { unblocking != nil }, set: { if !$0 { unblocking = nil } }),
        presenting: unblocking
      ) { block in
        Button(s.r("cancel"), role: .cancel) {}
        Button(s.r("community_unblock_confirm")) { Task { await unblock(block) } }
      }
      .alert(s.r("community_disable_title"), isPresented: $leaving) {
        Button(s.r("cancel"), role: .cancel) {}
        Button(s.r("community_disable_confirm"), role: .destructive) {
          membership.leave()
          changed()
        }
      } message: {
        Text(s.r("community_disable_body"))
      }
  }

  private func label(_ block: CommunityBlock) -> String {
    let nick = (block.nickname ?? "").trimmingCharacters(in: .whitespaces)
    return nick.isEmpty ? s.r("community_unknown_author") : nick
  }

  private func contact() {
    guard let url = URL(string: s.r("community_moderation_url")) else {
      note = s.r("community_safety_error")
      return
    }
    openURL(url) { accepted in
      if !accepted { s.message = s.moderationAddress }
    }
  }

  private func showBlocks() async {
    guard await session.requireAccount() else { return }
    guard !s.demo else {
      note = s.r("community_blocks_empty")
      return
    }
    do {
      let reply: CommunityBlocks = try await API.fetch(CommunityAPI.blocks())
      if reply.items.isEmpty {
        note = s.r("community_blocks_empty")
      } else {
        blocks = reply.items
        picking = true
      }
    } catch {
      note = s.r("community_safety_error")
    }
  }

  private func unblock(_ block: CommunityBlock) async {
    do {
      try await API.send(CommunityAPI.unblock(block.block_id))
      CommunityBlocklist.shared.remove(block: block.block_id)
      note = s.r("community_author_unblocked")
      changed()
    } catch {
      note = s.r("community_safety_error")
    }
  }
}

/// The authors the member blocked, each with Unblock (Android lists them in a dialog from
/// the rules; this is the same list as a screen, for the places that open it).
struct BlockedAuthorsView: View {
  @EnvironmentObject var s: Store
  @State private var blocks = [CommunityBlock]()
  @State private var loaded = false
  @State private var failed = false
  @State private var unblocking: CommunityBlock?
  @State private var note: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.sm) {
        if failed {
          ErrorNotice(text: s.r("community_safety_error"), retry: { Task { await load() } })
        } else if !loaded {
          ProgressView().tint(tone("primary")).frame(maxWidth: .infinity).padding(Space.xl)
        } else if blocks.isEmpty {
          Text(s.r("community_blocks_empty")).appFont(.body).foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(Space.xl)
        }
        ForEach(blocks) { block in row(block) }
      }
      .padding(.horizontal, Space.gutter).padding(.vertical, Space.md)
    }
    .pageTitle(s.r("community_manage_blocks"))
    .task { await load() }
    .refreshable { await load() }
    .alert(
      unblocking.map { s.r("community_unblock_title", label($0)) } ?? "",
      isPresented: Binding(get: { unblocking != nil }, set: { if !$0 { unblocking = nil } }),
      presenting: unblocking
    ) { block in
      Button(s.r("cancel"), role: .cancel) {}
      Button(s.r("community_unblock_confirm")) { Task { await unblock(block) } }
    }
    .snackbar($note)
  }

  private func row(_ block: CommunityBlock) -> some View {
    HStack(spacing: Space.md) {
      Avatar(name: block.nickname, size: 40)
      Text(label(block)).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(s.r("community_unblock_confirm")) { unblocking = block }
        .appButton(.text)
        .accessibilityIdentifier("unblock.\(block.block_id)")
    }
    .surfaceCard(padding: Space.md)
  }

  private func label(_ block: CommunityBlock) -> String {
    let nick = (block.nickname ?? "").trimmingCharacters(in: .whitespaces)
    return nick.isEmpty ? s.r("community_unknown_author") : nick
  }

  private func load() async {
    guard !s.demo else {
      loaded = true
      return
    }
    do {
      let reply: CommunityBlocks = try await API.fetch(CommunityAPI.blocks())
      blocks = reply.items
      failed = false
    } catch {
      if !CommunityFeedModel.cancelled(error) { failed = true }
    }
    loaded = true
  }

  private func unblock(_ block: CommunityBlock) async {
    do {
      try await API.send(CommunityAPI.unblock(block.block_id))
      CommunityBlocklist.shared.remove(block: block.block_id)
      blocks.removeAll { $0.block_id == block.block_id }
      note = s.r("community_author_unblocked")
    } catch {
      note = s.r("community_safety_error")
    }
  }
}

// MARK: activity

/// New answers on the member's posts, replies to their answers and their accepted
/// answers (`GET /api/community/activity`). There is no push on iPhone: the app calls
/// `refresh()` when it becomes active and when Community opens.
@MainActor
final class CommunityActivity: ObservableObject {
  static let shared = CommunityActivity()

  @Published private(set) var items = [ForumActivityItem]()
  @Published private(set) var unread = 0
  @Published private(set) var failure: ForumRefusal?
  private var ledger: ActivityLedger
  private let demo: Bool
  private static let storeKey = "community.activity"

  init() {
    #if DEBUG
      demo = ProcessInfo.processInfo.arguments.contains("-UITest")
    #else
      demo = false
    #endif
    // Only times and answer ids are kept: no account or token.
    if let data = UserDefaults.standard.data(forKey: Self.storeKey),
      let saved = try? JSONDecoder().decode(ActivityLedger.self, from: data)
    {
      ledger = saved
    } else {
      ledger = ActivityLedger()
    }
  }

  /// Asks the server for new activity. A guest has none.
  func refresh(signedIn: Bool = true) async {
    failure = nil
    guard !demo, signedIn else {
      items = []
      unread = 0
      return
    }
    do {
      let reply: ForumActivity = try await API.fetch(CommunityAPI.activity(since: 0))
      items = reply.items
      count()
    } catch APIError.signInRequired {
      failure = ForumRefusal(APIError.signInRequired)
      items = []
      unread = 0
    } catch {
      if !Task.isCancelled { failure = ForumRefusal(error) }
    }
  }

  /// The member opened a thread: its new answers are read.
  func markSeen(post: String) {
    ledger.markSeen(post: post, in: items)
    count()
  }

  func markAllSeen() {
    ledger.markAll(items)
    count()
  }

  var unreadItems: [ForumActivityItem] { ledger.unread(items) }

  private func count() {
    unread = ledger.unread(items).count
    if !demo, let data = try? JSONEncoder().encode(ledger) {
      UserDefaults.standard.set(data, forKey: Self.storeKey)
    }
  }
}

/// The member's community activity as Android's notification centre shows it
/// (`item_notification` rows: the type icon on its tinted disc, the title, the text, the
/// time and a red dot while unread). A tap opens the post.
struct ForumActivityView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @ObservedObject private var activity = CommunityActivity.shared

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if let failure = activity.failure {
          ErrorNotice(text: s.forumError(failure)) {
            Task { await activity.refresh(signedIn: session.signedIn) }
          }.padding(Space.gutter)
        } else if activity.items.isEmpty {
          Text(s.r("notifications_empty")).appFont(.body).foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(Space.xl)
        }
        ForEach(activity.items) { item in
          NavigationLink(value: ForumRoute.post(item.post_id)) {
            row(item)
          }
          .buttonStyle(.plain)
        }
      }
    }
    .pageTitle(s.r("notifications_title"))
    .toolbar {
      if activity.unread > 0 {
        ToolbarItem(placement: .topBarTrailing) {
          Button(s.r("notifications_mark_all_read")) { activity.markAllSeen() }
        }
      }
    }
    .task { await activity.refresh(signedIn: session.signedIn) }
    .refreshable { await activity.refresh(signedIn: session.signedIn) }
  }

  private func row(_ item: ForumActivityItem) -> some View {
    let accepted = item.type == "answer_accepted"
    return HStack(spacing: Space.md) {
      Group {
        if accepted {
          Icon("ic_check", size: 22).foregroundStyle(tone("primary"))
        } else {
          Icon("ic_comment", size: 22).foregroundStyle(tone("warning_amber"))
        }
      }
      .frame(width: 40, height: 40)
      .background(Circle().fill(accepted ? tone("primary_light") : tone("warning_amber_bg")))
      VStack(alignment: .leading, spacing: Space.xxs) {
        HStack(spacing: Space.sm) {
          Text(title(item)).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(s.ago(item.created_at)).appFont(.caption).foregroundStyle(ink)
        }
        Text(text(item)).appFont(.bodySmall).foregroundStyle(ink).lineLimit(2)
      }
      if activity.unreadItems.contains(item) {
        Circle().fill(tone("disease_red")).frame(width: 8, height: 8)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private func title(_ item: ForumActivityItem) -> String {
    switch item.type {
    case "answer_accepted": return s.r("forum_notif_accepted_title")
    case "reply_to_answer": return s.r("forum_notif_reply_title")
    default: return s.r("forum_notif_answer_title")
    }
  }

  private func text(_ item: ForumActivityItem) -> String {
    let given = (item.post_title ?? "").trimmingCharacters(in: .whitespaces)
    let post = given.isEmpty ? s.r("forum_kind_scan") : given
    let nick = item.nickname ?? ""
    switch item.type {
    case "answer_accepted": return s.r("forum_activity_accepted", post)
    case "reply_to_answer": return s.r("forum_activity_reply", nick, post)
    default: return s.r("forum_activity_answer", nick, post)
    }
  }
}
