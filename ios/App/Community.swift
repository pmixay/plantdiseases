import SwiftUI

/// The feed of the Community tab: filters, spaces, follows and paging. Network calls and
/// decisions are here or in PlantCore (`CommunityAPI`, `ForumList`), never in the views.
@MainActor
final class CommunityFeedModel: ObservableObject {
  @Published var filter = FeedFilter()
  @Published private(set) var posts = [ForumPost]()
  @Published private(set) var cursor: String?
  @Published private(set) var loading = false
  @Published private(set) var loaded = false
  @Published private(set) var failure: ForumRefusal?
  @Published private(set) var spaces = [ForumSpace]()
  @Published private(set) var spacesFailure: ForumRefusal?
  @Published private(set) var followed = Set<String>()
  @Published private(set) var following = false
  /// A moderator's decision to show once (`CommunityFragment.showNewDecision`).
  @Published var decision: ModNotice?

  private var generation = 0
  private static let decisionKey = "forum.decision_shown_at"

  static func cancelled(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
  }

  func reload(blocked: Set<String>) async {
    generation += 1
    let mine = generation
    loading = true
    failure = nil
    do {
      let page: ForumFeed = try await API.fetch(CommunityAPI.feed(filter))
      guard mine == generation else { return }
      posts = ForumList.merge([], page.items, blocked: blocked)
      cursor = page.next_cursor
    } catch {
      guard mine == generation, !Self.cancelled(error) else { return }
      posts = []
      cursor = nil
      failure = ForumRefusal(error)
    }
    loading = false
    loaded = true
  }

  func loadMore(blocked: Set<String>) async {
    guard let next = cursor, !loading else { return }
    failure = nil
    let mine = generation
    loading = true
    defer { if mine == generation { loading = false } }
    do {
      let page: ForumFeed = try await API.fetch(CommunityAPI.feed(filter, cursor: next))
      guard mine == generation else { return }
      posts = ForumList.merge(posts, page.items, blocked: blocked)
      cursor = page.next_cursor
    } catch {
      if mine == generation, !Self.cancelled(error) { failure = ForumRefusal(error) }
    }
  }

  func loadSpaces(signedIn: Bool) async {
    spacesFailure = nil
    if !signedIn { followed = [] }
    do {
      if spaces.isEmpty {
        let reply: ForumSpaces = try await API.fetch(CommunityAPI.spaces())
        spaces = reply.items
      }
      if signedIn {
        let reply: ForumFollowedSpaces = try await API.fetch(CommunityAPI.followedSpaces())
        if !Task.isCancelled { followed = Set(reply.items) }
      }
    } catch {
      if !Self.cancelled(error) { spacesFailure = ForumRefusal(error) }
    }
  }

  /// The newest moderator decision about the member's own content, once, and only while
  /// it is recent; after that it lives in the notification centre.
  func checkDecision() async {
    guard let reply: ModNotices = try? await API.fetch(CommunityAPI.notices()) else { return }
    let defaults = UserDefaults.standard
    let now = Int(Date().timeIntervalSince1970)
    let picked = ForumDecisionPopup.pick(
      reply.items, shownAt: defaults.integer(forKey: Self.decisionKey), now: now)
    defaults.set(picked.shownAt, forKey: Self.decisionKey)
    if let show = picked.show { decision = show }
  }

  /// Follow or unfollow, shown at once and put back if refused.
  func toggleFollow(_ slug: String, blocked: Set<String>) async -> ForumRefusal? {
    guard !following else { return nil }
    let before = followed
    let next = !before.contains(slug)
    if next { followed.insert(slug) } else { followed.remove(slug) }
    following = true
    defer { following = false }
    do {
      let reply: ForumSpaceFollowReply = try await API.fetch(try CommunityAPI.follow(slug, next))
      guard reply.following == next else {
        followed = before
        return ForumRefusal(APIError.invalid)
      }
      if filter.tab == .following { await reload(blocked: blocked) }
      return nil
    } catch {
      followed = before
      return ForumRefusal(error)
    }
  }

  /// A like shown at once and rolled back when the server refuses it.
  func toggleLike(_ post: ForumPost) async -> ForumRefusal? {
    let before = post.likeState
    let next = before.toggled()
    apply(post.id, next)
    do {
      let reply: ForumLikeReply = try await API.fetch(try CommunityAPI.like(post.id, next.liked))
      apply(post.id, LikeState(liked: reply.liked, count: reply.like_count))
      return nil
    } catch {
      apply(post.id, before)
      return ForumRefusal(error)
    }
  }

  private func apply(_ id: String, _ state: LikeState) {
    posts = ForumList.updating(posts, id) { $0.likeState = state }
  }
}

// MARK: Android's feed texts

extension Store {
  /// `CommunityFragment.TAB_LABELS`.
  func forumTab(_ tab: FeedTab) -> String {
    switch tab {
    case .all: return r("forum_tab_all")
    case .needsHelp: return r("forum_tab_needs_help")
    case .solved: return r("forum_tab_solved")
    case .mine: return r("forum_tab_mine")
    case .following: return r("forum_tab_following")
    }
  }

  /// `CommunityFragment.SORT_LABELS`.
  func forumSort(_ sort: FeedSort) -> String {
    switch sort {
    case .hot: return r("forum_sort_hot")
    case .new: return r("forum_sort_new")
    case .top: return r("forum_sort_top")
    }
  }

  /// `CommunityFragment.emptyText`.
  func forumEmpty(_ tab: FeedTab) -> String {
    switch tab {
    case .all: return r("forum_empty_all")
    case .needsHelp: return r("forum_empty_needs_help")
    case .solved: return r("forum_empty_solved")
    case .mine: return r("forum_empty_mine")
    case .following: return r("forum_empty_following")
    }
  }

  /// "Post removed: Spam" (`ForumUi.modNoticeHeading`).
  func forumNoticeHeading(_ notice: ModNotice) -> String {
    let action: String
    switch notice.action {
    case "remove":
      action = notice.target_type == "answer" ? r("mod_notice_answer_removed") : r("mod_notice_post_removed")
    case "hide_auto": action = r("mod_notice_hidden")
    case "warn": action = r("mod_notice_warned")
    case "mute": action = r("mod_notice_muted")
    case "ban": action = r("mod_notice_ban")
    case "lock": action = r("mod_notice_locked")
    case "move": action = r("mod_notice_moved")
    default: action = r("mod_action_other")
    }
    let reason: String
    switch notice.reason_code {
    case "spam": reason = r("mod_reason_spam")
    case "harassment": reason = r("mod_reason_harassment")
    case "dangerous_advice": reason = r("mod_reason_dangerous_advice")
    case "off_topic": reason = r("mod_reason_off_topic")
    case "inappropriate_image": reason = r("mod_reason_inappropriate_image")
    case "privacy": reason = r("mod_reason_privacy")
    case "duplicate": reason = r("mod_reason_duplicate")
    case "other_rules": reason = r("mod_reason_other")
    default: reason = r("mod_reason_reports")
    }
    return r("mod_notice_heading", action, reason)
  }
}

// MARK: the tab

/// The Community tab's root (`fragment_community.xml`, `CommunityFragment`): the header
/// with the rules book and the overflow menu, the search bar and the Filters chip, the
/// filters that differ from the default (each removable) with Follow for a space, the
/// feed, and the Ask button. The tab shell puts it in a `NavigationStack`.
struct Community: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @StateObject private var model = CommunityFeedModel()
  @ObservedObject private var blocks = CommunityBlocklist.shared
  @ObservedObject private var activity = CommunityActivity.shared
  @State private var route: ForumRoute?
  @State private var note: String?
  @State private var showFilters = false
  @State private var composing = false
  @State private var showRules = false
  @State private var contact = false
  @Environment(\.openURL) private var openURL
  @State private var searching = false
  @State private var staff: ModerationStaff?

  private var shown: [ForumPost] {
    model.posts.filter { ForumList.shows($0, blocked: blocks.authors) }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        header
        searchRow
        activeFilters
        if let failure = model.spacesFailure, model.failure == nil {
          ErrorNotice(text: s.forumError(failure)) {
            Task { await model.loadSpaces(signedIn: session.signedIn) }
          }.padding(Space.gutter)
        }
        feed
      }
      .padding(.bottom, 96)
    }
    .refreshable {
      guard !s.demo else { return }
      await model.reload(blocked: blocks.authors)
      await activity.refresh(signedIn: session.signedIn)
    }
    .tabPage()
    .floatingButton(icon: "ic_add", label: s.r("forum_ask"), identifier: "forumAsk", action: ask)
    .snackbar($note)
    .task(id: model.filter) {
      guard !s.demo else { return }
      await model.reload(blocked: blocks.authors)
    }
    .task(id: session.signedIn) {
      guard !s.demo else { return }
      await model.loadSpaces(signedIn: session.signedIn)
      await activity.refresh(signedIn: session.signedIn)
      if session.signedIn { await model.checkDecision() }
      // Android's `refreshStaff`: the roles decide whether the menu offers the staff tools.
      if session.signedIn {
        staff = try? await API.fetch(ModerationAPI.me())
      } else {
        staff = nil
      }
    }
    .forumDestinations()
    .alert(s.r("community_contact_moderation"), isPresented: $contact) {
      Button(s.t("Write email", "Написать письмо")) {
        guard let url = URL(string: s.r("community_moderation_url")) else {
          note = s.r("community_safety_error")
          return
        }
        openURL(url) { accepted in
          if !accepted { s.message = s.moderationAddress }
        }
      }
      Button(s.r("close"), role: .cancel) {}
    } message: {
      Text(s.moderationAddress)
    }
    .navigationDestination(item: $route) { ForumRouteView(route: $0) }
    .navigationDestination(isPresented: $showRules) { CommunityRulesView() }
    .navigationDestination(isPresented: $searching) { ForumSearchView() }
    .sheet(isPresented: $showFilters) {
      ForumFiltersSheet(filter: model.filter, spaces: model.spaces) { model.filter = $0 }
        .presentationDetents([.medium, .large])
        .signInGate()
    }
    .sheet(isPresented: $composing) {
      NavigationStack {
        ForumComposer(mode: .new) { post in
          composing = false
          route = .post(post.id)
          Task { await model.reload(blocked: blocks.authors) }
        }
      }
      .signInGate()
    }
    .alert(
      s.r("forum_decision_title"),
      isPresented: Binding(
        get: { model.decision != nil }, set: { if !$0 { model.decision = nil } })
    ) {
      Button(s.r("forum_close"), role: .cancel) { model.decision = nil }
      Button(s.r("forum_decision_details")) {
        let id = model.decision?.action_id
        model.decision = nil
        if let id { route = .decision(id) }
      }
    } message: {
      Text(decisionMessage)
    }
  }

  private var decisionMessage: String {
    guard let notice = model.decision else { return "" }
    var lines = [s.forumNoticeHeading(notice)]
    if let title = notice.post_title?.trimmingCharacters(in: .whitespaces), !title.isEmpty {
      lines.append(s.r("forum_quoted", title))
    }
    return lines.joined(separator: "\n")
  }

  // MARK: header

  private var header: some View {
    PageHeader(s.r("tab_community")) {
      // The member's answers and replies: Android brings them as notifications, which
      // the iPhone app does not have.
      if session.signedIn {
        HeaderIconButton(
          icon: "ic_bell", label: s.r("forum_answer_notifs_title"), badge: activity.unread
        ) { route = .activity }
      }
      HeaderIconButton(icon: "ic_menu_book", label: s.r("community_rules_page_title")) {
        showRules = true
      }
      .accessibilityIdentifier("communityRules")
      moreMenu
    }
  }

  /// `ForumMenu` of the overflow button: achievements, the staff tools for a member with
  /// a role and the map as on Android, then the blocked authors.
  private var moreMenu: some View {
    Menu {
      Button {
        Task {
          guard await session.requireAccount(.general) else { return }
          route = .achievements
        }
      } label: {
        MenuLabel(s.r("forum_my_achievements"), icon: "ic_trophy")
      }
      if staff?.isStaff == true {
        Button {
          route = .moderation
        } label: {
          MenuLabel(s.r("forum_moderation_tools"), icon: "ic_flag")
        }
        .accessibilityIdentifier("moderationTools")
      }
      Button {
        route = .map
      } label: {
        MenuLabel(s.r("community_map_title"), icon: "ic_world_map")
      }
      Button(s.r("community_contact_moderation")) { contact = true }
      if session.signedIn {
        Button {
          route = .blocks
        } label: {
          MenuLabel(s.r("community_manage_blocks"), icon: "ic_ban")
        }
      }
    } label: {
      Icon("ic_more_horiz", size: 24).foregroundStyle(ink)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(Text(s.r("forum_more")))
    .accessibilityIdentifier("communityMore")
  }

  // MARK: search and filters

  /// The search bar that opens the search screen, and the Filters chip beside it.
  private var searchRow: some View {
    AdaptiveRow {
      Button {
        searching = true
      } label: {
        HStack(spacing: 10) {
          Icon("ic_search", size: 20).foregroundStyle(tone("on_surface_secondary"))
          Text(s.r("forum_search")).appFont(.body).foregroundStyle(ink)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: 44)
        .background(tone("surface_container"), in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("forumSearch")
      Button {
        showFilters = true
      } label: {
        HStack(spacing: Space.sm) {
          Icon("ic_sort", size: 18).foregroundStyle(tone("primary"))
          Text(filtersTitle).appFont(size: TextSize.body, weight: .medium)
            .foregroundStyle(ink)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(tone("surface_container"), in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("forumFilters")
    }
    .padding(.horizontal, Space.gutter).padding(.top, Space.md)
  }

  private var filtersTitle: String {
    let count = model.filter.activeCount
    return count == 0 ? s.r("forum_filters") : s.r("forum_filters_active", count)
  }

  /// Only the filters that differ from the default, each removable, and Follow for a
  /// chosen space (`CommunityFragment.renderActiveFilters`).
  @ViewBuilder private var activeFilters: some View {
    let filter = model.filter
    if filter.activeCount > 0 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          if filter.tab != .all {
            ForumInputChip(text: s.forumTab(filter.tab), open: { showFilters = true }) {
              model.filter.tab = .all
            }
          }
          if let space = filter.space {
            let name = s.forumSpace(space, model.spaces)
            ForumInputChip(
              text: name, icon: model.spaces.first { $0.slug == space }?.icon ?? "leaf",
              open: { showFilters = true }
            ) { model.filter.space = nil }
          }
          if filter.sort != .hot && filter.tab != .needsHelp {
            ForumInputChip(text: s.forumSort(filter.sort), open: { showFilters = true }) {
              model.filter.sort = .hot
            }
          }
          if let space = filter.space { followChip(space) }
        }
        .padding(.horizontal, Space.gutter)
      }
      .padding(.top, Space.sm)
    }
  }

  private func followChip(_ slug: String) -> some View {
    let on = model.followed.contains(slug)
    let name = s.forumSpace(slug, model.spaces)
    return FilterChip(
      on ? s.r("forum_following_space") : s.r("forum_follow_space"), selected: on,
      icon: on ? nil : "ic_bell"
    ) {
      Task {
        guard await session.requireAccount(.follow) else { return }
        if let refusal = await model.toggleFollow(slug, blocked: blocks.authors) {
          note = s.forumError(refusal)
        }
      }
    }
    .accessibilityLabel(
      Text(
        on
          ? s.r("forum_unfollow_space_description", name)
          : s.r("forum_follow_space_description", name)))
  }

  // MARK: feed

  @ViewBuilder private var feed: some View {
    if shown.isEmpty {
      Group {
        if let failure = model.failure {
          ErrorNotice(text: s.forumError(failure)) {
            Task { await model.reload(blocked: blocks.authors) }
          }
          .padding(.horizontal, Space.gutter)
        } else if model.loading {
          ProgressView().frame(maxWidth: .infinity)
        } else if model.loaded || s.demo {
          Text(s.forumEmpty(model.filter.tab))
            .appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.xl3)
        }
      }
      .padding(.top, 48)
    } else {
      ForEach(Array(shown.enumerated()), id: \.element.id) { index, post in
        ForumPostCard(
          post: post, spaces: model.spaces, guest: !session.signedIn,
          open: { route = .post(post.id) }, like: { like(post) }, answer: { answer(post) }
        )
        .padding(.horizontal, Space.lg).padding(.top, 10)
        .onAppear {
          // Next page three cards before the end, as Android's scroll listener does.
          if index >= shown.count - 3 { Task { await model.loadMore(blocked: blocks.authors) } }
        }
      }
      if model.loading {
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.lg)
      } else if let failure = model.failure {
        ErrorNotice(text: s.forumError(failure)) {
          Task { await model.loadMore(blocked: blocks.authors) }
        }.padding(Space.gutter)
      }
    }
  }

  // MARK: actions

  private func like(_ post: ForumPost) {
    Task {
      guard await session.requireAccount(.like), post.likable else { return }
      if let refusal = await model.toggleLike(post) { note = s.forumError(refusal) }
    }
  }

  /// Answering is taking part: a guest is asked to sign in first.
  private func answer(_ post: ForumPost) {
    Task {
      guard await session.requireAccount(.answer) else { return }
      route = .post(post.id)
    }
  }

  private func ask() {
    Task {
      guard await session.requireAccount(.post) else { return }
      composing = true
    }
  }
}

/// An active filter under the header (`item_forum_active_filter.xml`): `primary_light`
/// with `primary_dark` text and a close icon; a tap opens the filters, the icon removes
/// the filter.
struct ForumInputChip: View {
  @EnvironmentObject var s: Store
  let text: String
  var icon: String? = nil
  let open: () -> Void
  let remove: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
    HStack(spacing: Space.xs) {
      Button(action: open) {
        HStack(spacing: Space.sm) {
          if let icon { ForumSpaceIcon(icon: icon).foregroundStyle(tone("primary")) }
          Text(text).appFont(.bodyMedium).foregroundStyle(tone("primary_dark"))
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Button(action: remove) {
        Icon("ic_close", size: 18).foregroundStyle(tone("primary_dark"))
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(s.r("forum_filter_remove", text)))
    }
    .padding(.leading, Space.md).padding(.trailing, Space.xs)
    .frame(minHeight: 32)
    .background(tone("primary_light"), in: shape)
  }
}

/// What to show, the space and the order, applied together (`sheet_forum_filters.xml`).
/// Mine and Following ask a guest to sign in when applied.
struct ForumFiltersSheet: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  @State var filter: FeedFilter
  let spaces: [ForumSpace]
  let apply: (FeedFilter) -> Void

  var body: some View {
    SheetScaffold(s.r("forum_filters"), close: { dismiss() }) {
      section(s.r("forum_filters_show")) {
        ForEach(FeedTab.allCases) { tab in
          ForumChoiceChip(s.forumTab(tab), selected: filter.tab == tab) { filter.tab = tab }
        }
      }
      section(s.r("forum_spaces")) {
        ForumChoiceChip(
          s.r("forum_all_spaces"), selected: filter.space == nil,
          leading: { ForumSpaceIcon(icon: "leaf") }
        ) { filter.space = nil }
        ForEach(spaces) { space in
          ForumChoiceChip(
            s.forumSpace(space.slug, spaces), selected: filter.space == space.slug,
            leading: { ForumSpaceIcon(icon: space.icon) }
          ) { filter.space = space.slug }
        }
      }
      if filter.tab != .needsHelp {
        section(s.r("forum_filters_sort")) {
          ForEach(FeedSort.allCases) { sort in
            ForumChoiceChip(s.forumSort(sort), selected: filter.sort == sort) { filter.sort = sort }
          }
        }
      }
    } buttons: {
      HStack(spacing: Space.sm) {
        Button(s.r("forum_filters_reset")) { filter = FeedFilter() }
          .appButton(.text)
          .accessibilityIdentifier("forumFiltersReset")
        Button(s.r("forum_filters_apply")) {
          Task {
            if filter.tab.needsAccount {
              guard await session.requireAccount(.general) else { return }
            }
            apply(filter)
            dismiss()
          }
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("forumFiltersApply")
      }
    }
  }

  private func section<Content: View>(
    _ title: String, @ViewBuilder chips: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(title).appFont(.title).foregroundStyle(ink).accessibilityAddTraits(.isHeader)
      ChipFlow { chips() }
    }
  }
}
