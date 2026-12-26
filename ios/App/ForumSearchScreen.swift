import SwiftUI

/// Community search (`ForumSearchActivity`): words in Russian or English, Solved and With
/// photos, a condition, or the last scan's condition and species. Requests wait 450 ms
/// after the last change, as on Android.
@MainActor
final class ForumSearchModel: ObservableObject {
  @Published var search = ForumSearch()
  @Published private(set) var results = [ForumPost]()
  @Published private(set) var terms = [String]()
  @Published private(set) var cursor: String?
  @Published private(set) var searching = false
  @Published private(set) var searched = false
  @Published private(set) var failure: ForumRefusal?
  @Published private(set) var spaces = [ForumSpace]()
  private var generation = 0

  func loadSpaces() async {
    if spaces.isEmpty, let reply: ForumSpaces = try? await API.fetch(CommunityAPI.spaces()) {
      spaces = reply.items
    }
  }

  func run(blocked: Set<String>, more: Bool = false) async {
    guard search.runnable else {
      generation += 1
      results = []
      terms = []
      cursor = nil
      searched = false
      searching = false
      failure = nil
      return
    }
    if more && (cursor == nil || searching) { return }
    generation += 1
    let mine = generation
    searching = true
    failure = nil
    do {
      let page: ForumFeed = try await API.fetch(
        CommunityAPI.search(search, cursor: more ? cursor : nil))
      guard mine == generation else { return }
      results = ForumList.merge(more ? results : [], page.items, blocked: blocked)
      cursor = page.next_cursor
      if let words = page.terms { terms = words }
    } catch {
      guard mine == generation, !CommunityFeedModel.cancelled(error) else { return }
      if !more { results = [] }
      failure = ForumRefusal(error)
    }
    searching = false
    searched = true
  }

  /// A like shown at once and rolled back when the server refuses it.
  func toggleLike(_ post: ForumPost) async -> ForumRefusal? {
    let before = post.likeState
    let next = before.toggled()
    results = ForumList.updating(results, post.id) { $0.likeState = next }
    do {
      let reply: ForumLikeReply = try await API.fetch(try CommunityAPI.like(post.id, next.liked))
      results = ForumList.updating(results, post.id) {
        $0.likeState = LikeState(liked: reply.liked, count: reply.like_count)
      }
      return nil
    } catch {
      results = ForumList.updating(results, post.id) { $0.likeState = before }
      return ForumRefusal(error)
    }
  }
}

/// `activity_forum_search.xml`: the field with its clear button, the filter chips, the
/// last-scan card, then the results or a centred line.
struct ForumSearchView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @StateObject private var model = ForumSearchModel()
  @ObservedObject private var blocks = CommunityBlocklist.shared
  @FocusState private var focused: Bool
  @State private var route: ForumRoute?
  @State private var note: String?
  @State private var pickingCondition = false

  private var found: [ForumPost] {
    model.results.filter { ForumList.shows($0, blocked: blocks.authors) }
  }
  private var lastScan: ForumScanQuery? { ForumScanQuery.latest(in: s.garden.scans) }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        field
        chips
        scanCard
        results
      }
      .padding(.bottom, Space.xl3)
    }
    .scrollDismissesKeyboard(.interactively)
    .pageTitle(s.r("forum_search"))
    .snackbar($note)
    .task { focused = true }
    .task {
      guard !s.demo else { return }
      await model.loadSpaces()
    }
    .task(id: model.search) {
      guard !s.demo else { return }
      try? await Task.sleep(nanoseconds: 450_000_000)
      guard !Task.isCancelled else { return }
      await model.run(blocked: blocks.authors)
    }
    .navigationDestination(item: $route) { ForumRouteView(route: $0) }
    .confirmationDialog(
      s.r("forum_filter_condition"), isPresented: $pickingCondition, titleVisibility: .visible
    ) {
      Button(s.r("forum_filter_any_condition")) {
        model.search.condition = nil
        model.search.species = nil
      }
      ForEach(ForumLabels.diagnosisKeys, id: \.self) { key in
        Button(s.forumCondition(key)) {
          model.search.condition = key
          model.search.species = nil
        }
      }
      Button(s.r("forum_cancel"), role: .cancel) {}
    }
  }

  // MARK: field and chips

  private var field: some View {
    HStack(spacing: 10) {
      Icon("ic_search", size: 20).foregroundStyle(tone("on_surface_secondary"))
      TextField(
        "", text: $model.search.text,
        prompt: Text(s.r("forum_search_hint")).foregroundStyle(ink)
      )
      .appFont(.body).foregroundStyle(ink)
      .focused($focused)
      .submitLabel(.search)
      .autocorrectionDisabled()
      .accessibilityIdentifier("forumSearchField")
      if !model.search.text.isEmpty || model.search.condition != nil || model.search.species != nil {
        Button {
          model.search.text = ""
          model.search.condition = nil
          model.search.species = nil
        } label: {
          Icon("ic_close", size: 20).foregroundStyle(tone("on_surface_secondary"))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(s.r("forum_clear_search")))
      }
    }
    .padding(.leading, Space.lg).padding(.trailing, Space.sm)
    .frame(minHeight: 48)
    .background(tone("surface_container"), in: Capsule())
    .padding(.horizontal, Space.gutter).padding(.top, Space.sm)
  }

  private var chips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        FilterChip(s.r("forum_filter_solved"), selected: model.search.solvedOnly) {
          model.search.solvedOnly.toggle()
        }
        FilterChip(s.r("forum_filter_photos"), selected: model.search.withPhotos) {
          model.search.withPhotos.toggle()
        }
        AssistChip(
          model.search.condition.map { s.forumCondition($0) } ?? s.r("forum_filter_condition"),
          icon: "ic_disease"
        ) { pickingCondition = true }
      }
      .padding(.horizontal, Space.gutter)
    }
    .padding(.top, Space.md)
  }

  /// "Search with your last scan": the newest scan's condition and species.
  @ViewBuilder private var scanCard: some View {
    if let scan = lastScan {
      Button {
        model.search.condition = scan.condition
        model.search.species = scan.species
      } label: {
        HStack(spacing: Space.md) {
          Icon("ic_scan", size: 28).foregroundStyle(tone("neutral_blue"))
          VStack(alignment: .leading, spacing: 2) {
            Text(s.r("forum_search_with_scan"))
              .appFont(size: TextSize.body, weight: .semibold).foregroundStyle(ink)
            Text(scanDetail(scan)).appFont(.caption).foregroundStyle(ink).lineLimit(2)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Icon("ic_chevron_right", size: 20).foregroundStyle(tone("neutral_blue"))
        }
        .padding(Space.md)
        .background(
          tone("neutral_blue_bg"),
          in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
      }
      .buttonStyle(.plain)
      .padding(.horizontal, Space.gutter).padding(.top, Space.md)
      .accessibilityIdentifier("forumSearchLastScan")
    }
  }

  private func scanDetail(_ scan: ForumScanQuery) -> String {
    let label = s.forumCondition(scan.condition)
    guard let species = scan.species else { return label }
    return s.r("forum_scan_search_detail", species, label)
  }

  // MARK: results

  @ViewBuilder private var results: some View {
    if found.isEmpty {
      Group {
        if let failure = model.failure {
          ErrorNotice(text: s.forumError(failure)) {
            Task { await model.run(blocked: blocks.authors) }
          }
          .padding(.horizontal, Space.gutter)
        } else if model.searching {
          ProgressView().frame(maxWidth: .infinity)
        } else {
          Text(model.searched ? s.r("forum_search_empty") : s.r("forum_search_prompt"))
            .appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.xl3)
        }
      }
      .padding(.top, 48)
    } else {
      ForEach(Array(found.enumerated()), id: \.element.id) { index, post in
        ForumPostCard(
          post: post, spaces: model.spaces, guest: !session.signedIn, terms: model.terms,
          open: { route = .post(post.id) }, like: { like(post) },
          answer: { route = .post(post.id) }
        )
        .padding(.horizontal, Space.lg).padding(.top, 10)
        .onAppear {
          if index >= found.count - 3 { Task { await model.run(blocked: blocks.authors, more: true) } }
        }
      }
      if let failure = model.failure {
        ErrorNotice(text: s.forumError(failure)) {
          Task { await model.run(blocked: blocks.authors, more: true) }
        }.padding(Space.gutter)
      }
    }
  }

  private func like(_ post: ForumPost) {
    Task {
      guard await session.requireAccount(.like), post.likable else { return }
      if let refusal = await model.toggleLike(post) { note = s.forumError(refusal) }
    }
  }
}
