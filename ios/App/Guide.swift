import SwiftUI

/// The plant-care guide (Android's GuideActivity over GuideFragment): the search field, the
/// recent searches, the five tabs and the article cards. A search of two or more letters
/// looks through every tab; a tap opens the article as a sheet (GuideDetailSheet). Every
/// article ships with the app, so there is no offline notice.
struct Guide: View {
  @EnvironmentObject var s: Store
  @State private var query = ""
  /// The query the list shows, 300 ms after typing stops (`GuideFragment`'s debounce).
  @State private var applied = ""
  @State private var category: GuideArticle.Category = .diseases
  @State private var opened: GuideArticle?
  @State private var recent: [String] = GuideRecentSearches.load()
  @FocusState private var searching: Bool

  init() {}

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        GuideSearchBox(text: $query, prompt: s.r("search_guide"), focused: $searching)
          .padding(.horizontal, Space.lg).padding(.top, Space.sm).padding(.bottom, Space.xs)
        if searching && query.isEmpty && !recent.isEmpty { recentRow }
        GuideTabs(selection: $category)
        list
      }
    }
    .scrollDismissesKeyboard(.immediately)
    .pageTitle(s.r("tab_guide"))
    .task(id: query) { await debounce() }
    .sheet(item: $opened) { article in
      GuideSheet(article: article)
    }
  }

  private func debounce() async {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= GuideCatalog.minimumQuery else {
      applied = ""
      return
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    if !Task.isCancelled { applied = trimmed }
  }

  private var recentRow: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(recent, id: \.self) { item in
          AssistChip(item) {
            query = item
            searching = false
          }
        }
      }
      .padding(.horizontal, Space.lg).padding(.vertical, Space.xs)
    }
  }

  @ViewBuilder private var list: some View {
    let found: [GuideArticle]? = GuideCatalog.search(applied, text: { name in s.r(name) })
    if let found, found.isEmpty {
      VStack(spacing: Space.lg) {
        Icon("ic_guide", size: 80).foregroundStyle(tone("primary_variant"))
        Text(s.r("guide_search_empty", applied))
          .appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
      }
      .padding(.horizontal, Space.xl3).padding(.top, 64)
      .frame(maxWidth: .infinity)
    } else {
      LazyVStack(spacing: Space.sm) {
        ForEach(found ?? GuideCatalog.articles(in: category)) { article in
          GuideRow(article: article, query: applied) { open(article) }
        }
      }
      .padding(.horizontal, Space.gutter).padding(.vertical, Space.lg)
    }
  }

  private func open(_ article: GuideArticle) {
    if applied.count >= GuideCatalog.minimumQuery {
      recent = GuideCatalog.recent(recent, adding: applied)
      if !s.demo { GuideRecentSearches.save(recent) }
    }
    opened = article
  }
}

/// The recent guide searches, kept on this phone only (Android's `recent_searches`).
enum GuideRecentSearches {
  private static let key = "guide.recentSearches"

  static func load() -> [String] {
    Array((UserDefaults.standard.stringArray(forKey: key) ?? []).prefix(GuideCatalog.recentLimit))
  }

  static func save(_ list: [String]) { UserDefaults.standard.set(list, forKey: key) }
}

extension GuideArticle.Category {
  @MainActor
  func title(_ s: Store) -> String {
    switch self {
    case .diseases: return s.r("cat_diseases")
    case .pests: return s.r("cat_pests")
    case .watering: return s.r("cat_watering")
    case .care: return s.r("cat_care")
    case .help: return s.r("cat_help")
    }
  }

  /// The icon colour of a row (`GuideAdapter.getCategoryStyle`).
  var tint: Color {
    switch self {
    case .diseases: return tone("disease_red")
    case .pests: return tone("warning_amber")
    case .watering: return tone("watering_blue")
    case .care: return tone("healthy_green")
    case .help: return tone("primary")
    }
  }

  /// The circle behind it (`bg_category_*`).
  var fill: Color {
    switch self {
    case .diseases: return tone("soft_error_icon_bg")
    case .pests: return tone("warning_amber_bg")
    case .watering: return tone("neutral_blue_bg")
    case .care, .help: return tone("primary_light")
    }
  }
}

/// The guide's search field (`Widget.Material3.TextInputLayout.OutlinedBox` with the search
/// icon, a hint and the clear button), `radius_md` corners.
struct GuideSearchBox: View {
  @EnvironmentObject var s: Store
  @Binding var text: String
  let prompt: String
  var focused: FocusState<Bool>.Binding

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    HStack(spacing: Space.md) {
      Icon("ic_search", size: 24).foregroundStyle(mutedInk)
      TextField("", text: $text, prompt: Text(prompt).foregroundStyle(ink))
        .appFont(.body).foregroundStyle(ink)
        .focused(focused)
        .submitLabel(.search)
        .autocorrectionDisabled()
        .accessibilityLabel(Text(prompt))
        .accessibilityIdentifier("guideSearch")
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Icon("ic_close", size: 20).foregroundStyle(mutedInk)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(s.r("close")))
      }
    }
    .padding(.horizontal, Space.md)
    .frame(minHeight: 56)
    .background(tone("background"), in: shape)
    .overlay(
      shape.strokeBorder(
        focused.wrappedValue ? tone("primary") : tone("card_stroke"),
        lineWidth: focused.wrappedValue ? Stroke.focus : Stroke.hairline))
  }
}

/// The guide's scrollable tab strip (`TabLayout`): the chosen tab in `primary` with a 3pt
/// indicator under it, the others in ink.
struct GuideTabs: View {
  @EnvironmentObject var s: Store
  @Binding var selection: GuideArticle.Category

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 0) {
        ForEach(GuideArticle.Category.allCases, id: \.rawValue) { category in
          tab(category)
        }
      }
      .padding(.horizontal, Space.sm)
    }
    .overlay(alignment: .bottom) { Hairline() }
  }

  private func tab(_ category: GuideArticle.Category) -> some View {
    let chosen = category == selection
    return Button {
      selection = category
    } label: {
      Text(category.title(s))
        .appFont(.bodyMedium)
        .foregroundStyle(chosen ? tone("primary") : ink)
        .padding(.horizontal, Space.md)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) {
          Rectangle().fill(chosen ? tone("primary") : Color.clear).frame(height: 3)
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier("guideTab." + String(category.rawValue))
  }
}

/// One article card (`item_guide.xml`): the category-coloured icon disc, the title and the
/// description (the search match highlighted), and a chevron.
struct GuideRow: View {
  @EnvironmentObject var s: Store
  let article: GuideArticle
  let query: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.md) {
        Icon(article.icon, size: 26, tinted: true)
          .foregroundStyle(article.category.tint)
          .frame(width: 44, height: 44)
          .background(article.category.fill, in: Circle())
        VStack(alignment: .leading, spacing: Space.xs) {
          GuideText.highlighted(s.r(article.titleName), query)
            .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
            .lineLimit(2)
          GuideText.highlighted(s.r(article.descriptionName), query)
            .appFont(.bodySmall).foregroundStyle(ink)
            .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_right", size: 24).foregroundStyle(mutedInk)
      }
      .padding(.leading, Space.lg).padding(.trailing, Space.md).padding(.vertical, Space.md)
      .frame(minHeight: 80)
      .surfaceCard(padding: 0)
      .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("guide." + article.id)
  }
}

/// Text helpers of the guide: the search highlight and the in-article links.
enum GuideText {
  /// The scheme of an in-article link (`ContentLinks`); the rest of the URL is the token.
  static let linkScheme = "plantdiseases-guide"

  static func highlighted(_ text: String, _ query: String) -> Text {
    var out = AttributedString()
    for piece in GuideCatalog.highlight(text, query) {
      var part = AttributedString(piece.text)
      if piece.match { part.backgroundColor = tone("search_highlight") }
      out += part
    }
    return Text(out)
  }

  /// `[label](token)` markers as tappable links in `primary`.
  static func linked(_ raw: String) -> Text {
    var out = AttributedString()
    for run in GuideArticleText.runs(raw) {
      var part = AttributedString(run.text)
      if let token = run.link, let url = URL(string: linkScheme + ":" + token) {
        part.link = url
        part.foregroundColor = tone("primary")
      }
      out += part
    }
    return Text(out)
  }

  static func token(_ url: URL) -> String? {
    let raw = url.absoluteString
    guard raw.hasPrefix(linkScheme + ":") else { return nil }
    return String(raw.dropFirst(linkScheme.count + 1))
  }
}

/// The guide page of a class key or of any of Android's guide ids, opened from the result,
/// Home, the species page and the doctor's replies (`GuideDetailActivity`).
struct GuideTopicView: View {
  @EnvironmentObject var s: Store
  let topic: GuideTopic

  init(topic: GuideTopic) { self.topic = topic }

  var body: some View {
    if let article = topic.article {
      GuideArticlePage(article: article)
    } else {
      ScrollView {
        EmptyState(icon: "ic_guide", title: topic.name(s.russian), text: "")
          .padding(.top, Space.xl3)
      }
      .pageTitle(topic.name(s.russian))
    }
  }
}
