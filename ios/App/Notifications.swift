import SwiftUI

/// The notification centre's rows, kept on this phone (Android's `notifications` table).
/// The file is written with complete file protection; demo mode keeps it in memory only.
@MainActor
final class NotificationsCenter: ObservableObject {
  static let shared = NotificationsCenter()

  @Published private(set) var log = NotificationsLog()
  /// Moderators' decisions as last fetched, kept in memory for the rows that open in place.
  @Published private(set) var decisions: ModNotices?
  /// False until a sync ended, so an open decision says "loading" rather than "could not
  /// load".
  @Published private(set) var decisionsLoaded = false
  @Published private(set) var syncFailed = false
  @Published private(set) var saveFailed = false
  private let demo: Bool
  private let file = URL.applicationSupportDirectory.appendingPathComponent("notifications.json")

  init() {
    #if DEBUG
      demo = ProcessInfo.processInfo.arguments.contains("-UITest")
    #else
      demo = false
    #endif
    if !demo, let data = try? Data(contentsOf: file),
      let saved = try? JSONDecoder().decode(NotificationsLog.self, from: data)
    {
      log = saved
    }
  }

  var unread: Int { log.unreadCount }

  /// Records what is new: care reminders of the garden that came due and, for a member,
  /// Community answers and moderators' decisions the server reports.
  func sync(_ s: Store, signedIn: Bool) async {
    let now = Date()
    for event in NotificationsPlan.reminderEvents(s.garden, now: now, russian: s.russian) {
      record(event, s, read: false)
    }
    syncFailed = false
    if !demo && signedIn {
      let activity: ForumActivity? = try? await API.fetch(CommunityAPI.activity(since: 0))
      let notices: ModNotices? = try? await API.fetch(CommunityAPI.notices())
      guard !Task.isCancelled else { return }
      syncFailed = activity == nil || notices == nil
      if let notices { decisions = notices }
      if activity != nil || notices != nil {
        let watermark = log.forumWatermark
        let events = NotificationsPlan.forumEvents(
          activity: activity?.items ?? [], decisions: notices?.items ?? [], watermark: watermark)
        let seconds = Int(now.timeIntervalSince1970)
        for event in events {
          let read = NotificationsPlan.arrivesRead(createdAt: event.createdAt, watermark: watermark, now: seconds)
          record(event, s, read: read)
        }
        if !syncFailed, let newest = events.map(\.createdAt).max() { log.forumWatermark = max(watermark, newest) }
      }
    }
    decisionsLoaded = true
    save()
  }

  private func record(_ event: NotificationsPlan.Event, _ s: Store, read: Bool) {
    let created = Date(timeIntervalSince1970: TimeInterval(event.createdAt))
    log.insert(
      NotificationEntry(
        id: event.id, type: event.type, title: Self.text(event.title, s), body: Self.text(event.body, s),
        deeplink: event.deeplink, createdAt: created, readAt: read ? created : nil))
  }

  /// A planned text in the app's language.
  static func text(_ text: NotificationsPlan.Text, _ s: Store) -> String {
    let values: [Any] = text.arguments.map { argument -> Any in
      switch argument {
      case .text(let value): return value
      case .resource(let name): return AndroidStrings.bundled?.text(name, russian: s.russian) ?? name
      }
    }
    if text.name.isEmpty { return values.first.map { "\($0)" } ?? "" }
    return AndroidStrings.bundled?.text(text.name, russian: s.russian, values) ?? text.name
  }

  func markRead(_ id: String) { change { $0.markRead(id) } }
  func markAllRead() { change { $0.markAllRead() } }
  func delete(_ id: String) { change { $0.delete(id) } }
  func clear() { change { $0.clear() } }

  private func change(_ edit: (inout NotificationsLog) -> Void) {
    edit(&log)
    save()
  }

  private func save() {
    guard !demo else { return }
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(log).write(to: file, options: [.atomic, .completeFileProtection])
      saveFailed = false
    } catch {
      saveFailed = true
    }
  }
}

/// The notification centre (`activity_notifications.xml`): unread rows under "New", the
/// rest under "Earlier", swipe to dismiss one, the menu marks all read or clears the list.
/// A tap marks a row read and opens its post or the plant. A moderator's decision opens in
/// place instead, with its post, the member's mute or ban and the Appeal button; it stays
/// under "New" while the screen is open. `decision` opens the screen on that decision.
struct NotificationsView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var center = NotificationsCenter.shared
  @State private var clearing = false
  @State private var target: NotificationsPlan.Target?
  @State private var expanded: String?
  @State private var kept = Set<String>()
  @State private var pending: String?
  @State private var appealing: ModNotice?
  @State private var note: String?

  init(decision: String? = nil) {
    _pending = State(initialValue: decision)
  }

  var body: some View {
    let sections = center.log.sections(keepingNew: kept)
    Group {
      if sections.unread.isEmpty && sections.read.isEmpty {
        empty
      } else {
        ScrollViewReader { proxy in
          List {
            section(s.r("notifications_section_new"), sections.unread)
            section(s.r("notifications_section_earlier"), sections.read)
          }
          .listStyle(.plain)
          .environment(\.defaultMinListRowHeight, 0)
          .task(id: center.log.entries.count) { openPending(proxy) }
        }
      }
    }
    .safeAreaInset(edge: .top) {
      if center.syncFailed || center.saveFailed {
        ErrorNotice(text: center.saveFailed
          ? s.t("Changes to notifications could not be saved.", "Не удалось сохранить изменения уведомлений.")
          : s.t("Could not refresh notifications.", "Не удалось обновить уведомления.")) {
          Task { await center.sync(s, signedIn: session.signedIn) }
        }.padding(Space.sm)
      }
    }
    .pageTitle(s.r("notifications_title"))
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button(s.r("notifications_mark_all_read")) { center.markAllRead() }
          Button(s.r("notifications_clear_all"), role: .destructive) { clearing = true }
        } label: {
          Image(systemName: "ellipsis").foregroundStyle(ink)
        }
        .accessibilityLabel(Text(s.r("forum_more")))
        .accessibilityIdentifier("notificationsMenu")
      }
    }
    .alert(s.r("notifications_clear_confirm_title"), isPresented: $clearing) {
      Button(s.r("cancel"), role: .cancel) {}
      Button(s.r("notifications_clear_all"), role: .destructive) { center.clear() }
    } message: {
      Text(s.r("notifications_clear_confirm_body"))
    }
    .navigationDestination(
      isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })
    ) {
      NotificationsDestination(target: target)
    }
    .forumDestinations()
    .task { await center.sync(s, signedIn: session.signedIn) }
    .refreshable { await center.sync(s, signedIn: session.signedIn) }
    .sheet(item: $appealing) { notice in
      ModerationAppealSheet(notice: notice) { outcome in
        appealing = nil
        if let outcome { note = outcome }
        Task { await center.sync(s, signedIn: session.signedIn) }
      }
    }
    .snackbar($note)
  }

  private var empty: some View {
    VStack(spacing: Space.lg) {
      Icon("ic_bell", size: 64).foregroundStyle(mutedInk)
      Text(s.r("notifications_empty"))
        .appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
    }
    .padding(.horizontal, Space.xl2)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("notificationsEmpty")
  }

  @ViewBuilder
  private func section(_ title: String, _ rows: [NotificationEntry]) -> some View {
    if !rows.isEmpty {
      Section {
        ForEach(rows) { entry in
          let isOpen = expanded == entry.id && entry.type == NotificationsPlan.typeDecision
          VStack(spacing: 0) {
            NotificationsRow(entry: entry, expanded: isOpen) { open(entry) }
            if isOpen { details(entry) }
          }
          .id(entry.id)
          .listRowInsets(EdgeInsets())
          .listRowSeparator(.hidden)
          .listRowBackground(Color.clear)
          .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
              center.delete(entry.id)
            } label: {
              Text(s.r("delete"))
            }
          }
          .swipeActions(edge: .leading) {
            Button(role: .destructive) {
              center.delete(entry.id)
            } label: {
              Text(s.r("delete"))
            }
          }
        }
      } header: {
        Text(title.uppercased()).tracking(0.72)
          .appFont(size: TextSize.caption, weight: .medium).foregroundStyle(ink)
          .padding(.top, Space.lg).padding(.bottom, Space.xs)
          .frame(maxWidth: .infinity, alignment: .leading)
          .listRowInsets(EdgeInsets(top: 0, leading: Space.lg, bottom: 0, trailing: Space.lg))
      }
      .listSectionSeparator(.hidden)
    }
  }

  private func details(_ entry: NotificationEntry) -> some View {
    let id = NotificationsPlan.decisionID(entry.deeplink)
    let decisions = center.decisions?.items ?? []
    let notice = decisions.first { $0.action_id == id }
    let holder = NotificationsPlan.sanctionHolder(decisions)
    return DecisionDetails(
      notice: notice, loaded: center.decisionsLoaded,
      sanction: notice != nil && notice?.action_id == holder ? center.decisions?.active_sanction : nil,
      appeal: { appealing = $0 },
      openPost: { target = .post($0, answer: nil) })
  }

  /// Opens the decision the screen was asked for once its row is in the list.
  private func openPending(_ proxy: ScrollViewProxy) {
    guard let pending,
      let entry = center.log.entries.first(where: { NotificationsPlan.decisionID($0.deeplink) == pending })
    else { return }
    self.pending = nil
    if entry.unread { kept.insert(entry.id) }
    expanded = entry.id
    center.markRead(entry.id)
    proxy.scrollTo(entry.id, anchor: .top)
  }

  private func open(_ entry: NotificationEntry) {
    if entry.type == NotificationsPlan.typeDecision {
      if entry.unread { kept.insert(entry.id) }
      withAnimation { expanded = expanded == entry.id ? nil : entry.id }
      center.markRead(entry.id)
      return
    }
    center.markRead(entry.id)
    if let found = NotificationsPlan.target(entry.deeplink) {
      if case .plant(let id) = found, s.garden.plant(id) == nil {
        note = s.t("This plant is no longer in your garden.", "Этого растения больше нет в саду.")
        return
      }
      target = found
    } else {
      note = s.t("This item is no longer available.", "Этот материал больше недоступен.")
    }
  }
}

/// One row (`item_notification.xml`): the type icon on its tinted disc, the title and the
/// relative time, the body, and a red dot while unread. An open decision shows its whole
/// body, with `DecisionDetails` under it.
struct NotificationsRow: View {
  @EnvironmentObject var s: Store
  let entry: NotificationEntry
  var expanded = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.md) {
        Icon(style.icon, size: 22)
          .foregroundStyle(style.ink)
          .frame(width: 40, height: 40)
          .background(style.fill, in: Circle())
        VStack(alignment: .leading, spacing: Space.xxs) {
          HStack(spacing: Space.sm) {
            Text(entry.title).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(1)
              .frame(maxWidth: .infinity, alignment: .leading)
            Text(age).appFont(.caption).foregroundStyle(ink)
          }
          if !entry.body.isEmpty {
            Text(entry.body).appFont(.bodySmall).foregroundStyle(ink).lineLimit(expanded ? nil : 2)
          }
        }
        if entry.unread {
          Circle().fill(tone("disease_red")).frame(width: 8, height: 8)
            .padding(.leading, Space.xs)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, Space.lg).padding(.top, Space.md)
      .padding(.bottom, expanded ? Space.xs : Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(entry.unread ? .isSelected : [])
  }

  /// Android's abbreviated relative time ("5 min ago").
  private var age: String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.locale = Locale(identifier: s.locale)
    return formatter.localizedString(for: entry.createdAt, relativeTo: Date())
  }

  /// `NotificationsAdapter.Style`.
  private var style: (icon: String, ink: Color, fill: Color) {
    switch entry.type {
    case NotificationsPlan.typeAnswer: return ("ic_comment", tone("warning_amber"), tone("warning_amber_bg"))
    case NotificationsPlan.typeAccepted: return ("ic_check", tone("primary"), tone("primary_light"))
    case NotificationsPlan.typeDecision: return ("ic_flag", tone("disease_red"), tone("disease_red_bg"))
    case "community": return ("ic_community", tone("primary"), tone("primary_light"))
    case NotificationsPlan.typeReminder: return ("ic_watering", tone("neutral_blue"), tone("neutral_blue_bg"))
    case "garden": return ("ic_garden", tone("primary"), tone("primary_light"))
    default: return ("ic_bell", tone("on_surface_secondary"), tone("surface_container"))
    }
  }
}

/// Where a notification leads (`NotificationRouter`). A decision opens in place, never here.
struct NotificationsDestination: View {
  let target: NotificationsPlan.Target?

  var body: some View {
    switch target {
    case .post(let id, _):
      ForumRouteView(route: .post(id))
    case .plant(let id):
      PlantDetail(plantID: id)
    case .decision, nil:
      EmptyView()
    }
  }
}

/// A moderator's decision opened in its row (`item_notification.xml`, `decision_details`):
/// the post it is about, the member's mute or ban (on the newest mute or ban), whether it
/// was automatic and the appeal state, then the tonal Appeal button and Open. A decision
/// the last sync did not bring says it is loading or could not be loaded.
struct DecisionDetails: View {
  @EnvironmentObject var s: Store
  let notice: ModNotice?
  let loaded: Bool
  let sanction: ActiveSanction?
  let appeal: (ModNotice) -> Void
  let openPost: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      if let notice {
        let title = (notice.post_title ?? "").trimmingCharacters(in: .whitespaces)
        if !title.isEmpty {
          Text(s.r("forum_quoted", title)).appFont(.bodySmall).foregroundStyle(ink).lineLimit(4)
        }
        if let sanction {
          HStack(spacing: Space.sm) {
            Icon("ic_ban", size: 20).foregroundStyle(tone("disease_red"))
            Text(sanctionText(sanction)).appFont(.bodySmall).foregroundStyle(ink)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(Space.sm)
          .background(tone("disease_red_bg"))
          .accessibilityElement(children: .combine)
        }
        let line = meta(notice)
        if !line.isEmpty {
          Text(line).appFont(.caption).foregroundStyle(ink).lineLimit(1)
        }
        let post = notice.action == "remove" ? nil : notice.post_id
        if notice.can_appeal == true || post != nil {
          HStack(spacing: Space.xs) {
            if notice.can_appeal == true {
              Button(s.r("mod_appeal")) { appeal(notice) }.appButton(.tonal)
                .accessibilityIdentifier("decisionAppeal")
            }
            if let post {
              Button(s.r("mod_open")) { openPost(post) }.appButton(.text)
            }
          }
        }
      } else {
        Text(s.r(loaded ? "mod_notice_unavailable" : "mod_notice_loading"))
          .appFont(.bodySmall).foregroundStyle(ink)
      }
    }
    .padding(.leading, Space.lg + 40 + Space.md)
    .padding(.trailing, Space.lg)
    .padding(.bottom, Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func sanctionText(_ sanction: ActiveSanction) -> String {
    let until = s.moment(sanction.until)
    if sanction.kind == "ban" {
      guard let until else { return s.r("mod_notice_banned") }
      return s.r("mod_notice_banned_until", until)
    }
    return s.r("mod_notice_muted_until", until ?? "")
  }

  private func meta(_ notice: ModNotice) -> String {
    var parts = [String]()
    if notice.automatic == true { parts.append(s.r("mod_notice_automatic")) }
    if let state = notice.appeal_state {
      switch state {
      case "overturned": parts.append(s.r("mod_appeal_state_overturned"))
      case "upheld": parts.append(s.r("mod_appeal_state_upheld"))
      default: parts.append(s.r("mod_appeal_state_pending"))
      }
    }
    return parts.joined(separator: ", ")
  }
}
