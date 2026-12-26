import Foundation

/// One article of Android's plant-care guide (`GuideDataProvider`): its id, its drawable and
/// its tab. The texts are Android's string resources `guide_<id>_title`, `_description` and
/// `_content` in `strings_guide.xml`, read through the resources bridge.
struct GuideArticle: Identifiable, Equatable {
  /// The guide's tabs in Android's order (`GuideFragment.setupTabs`).
  enum Category: Int, CaseIterable {
    case diseases, pests, watering, care, help
  }

  let id: String
  /// The vector drawable of the list row and the article header.
  let icon: String
  let category: Category

  var titleName: String { "guide_" + id + "_title" }
  var descriptionName: String { "guide_" + id + "_description" }
  var contentName: String { "guide_" + id + "_content" }
}

enum GuideCatalog {
  /// Every article in Android's order. The list of a tab keeps this order.
  static let articles: [GuideArticle] = [
    GuideArticle(id: "powdery_mildew", icon: "ic_disease_powdery_mildew", category: .diseases),
    GuideArticle(id: "leaf_spot", icon: "ic_disease_leaf_spot", category: .diseases),
    GuideArticle(id: "blight", icon: "ic_disease_blight", category: .diseases),
    GuideArticle(id: "root_rot", icon: "ic_disease_root_rot", category: .diseases),
    GuideArticle(id: "leaf_mold", icon: "ic_disease_leaf_mold", category: .diseases),
    GuideArticle(id: "viral_disease", icon: "ic_disease_viral", category: .diseases),
    GuideArticle(id: "rust", icon: "ic_disease_rust", category: .diseases),
    GuideArticle(id: "botrytis", icon: "ic_disease_botrytis", category: .diseases),
    GuideArticle(id: "spider_mites", icon: "ic_pest", category: .pests),
    GuideArticle(id: "aphids", icon: "ic_pest", category: .pests),
    GuideArticle(id: "mealybugs", icon: "ic_pest", category: .pests),
    GuideArticle(id: "scale_insects", icon: "ic_pest", category: .pests),
    GuideArticle(id: "watering_basics", icon: "ic_watering", category: .watering),
    GuideArticle(id: "humidity_guide", icon: "ic_watering", category: .watering),
    GuideArticle(id: "light_guide", icon: "ic_light", category: .care),
    GuideArticle(id: "repotting", icon: "ic_care", category: .care),
    GuideArticle(id: "fertilizing", icon: "ic_care", category: .care),
    GuideArticle(id: "soil_guide", icon: "ic_care", category: .care),
    GuideArticle(id: "seasonal_care", icon: "ic_care", category: .care),
    GuideArticle(id: "healthy", icon: "ic_healthy", category: .care),
    GuideArticle(id: "leaf_scorch_underwatering", icon: "ic_watering", category: .diseases),
    GuideArticle(id: "nutrient_deficiency", icon: "ic_care", category: .diseases),
    GuideArticle(id: "edema", icon: "ic_disease", category: .diseases),
    GuideArticle(id: "sunburn_or_scorch", icon: "ic_light", category: .diseases),
    GuideArticle(id: "pests", icon: "ic_pest", category: .pests),
    GuideArticle(id: "understanding_results", icon: "ic_scan", category: .help),
  ]

  static func article(_ id: String?) -> GuideArticle? {
    guard let id else { return nil }
    return articles.first { $0.id == id }
  }

  static func articles(in category: GuideArticle.Category) -> [GuideArticle] {
    articles.filter { $0.category == category }
  }

  /// Class keys whose article has another id (`DiseaseCatalog.aliases`). Every other class
  /// key is its own article id.
  private static let aliases: [String: String] = [
    "gray_mold_botrytis": "botrytis",
    "leaf_spot_fungal": "leaf_spot",
    "bacterial_leaf_spot": "leaf_spot",
    "mealybug": "mealybugs",
    "scale": "scale_insects",
  ]

  /// The article of a class key or of an article id, nil when there is none (`not_a_plant`).
  static func article(forClass key: String?) -> GuideArticle? {
    guard let raw = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty
    else { return nil }
    return article(aliases[raw] ?? raw)
  }

  /// Articles with an example photo (`GuideDataProvider.EXAMPLE_PHOTO_KEYS`): the server
  /// serves it at `guide/photo/<id>`.
  static let photoIDs: Set<String> = [
    "powdery_mildew", "leaf_spot", "blight", "root_rot", "leaf_mold", "viral_disease", "rust",
    "botrytis", "spider_mites", "aphids", "mealybugs", "scale_insects", "leaf_scorch_underwatering",
    "nutrient_deficiency", "edema", "sunburn_or_scorch", "pests", "healthy",
  ]

  /// The class photos bundled with the iPhone app (`docs/assets/classes`), by article id.
  private static let bundledPhotos: [String: String] = [
    "botrytis": "gray_mold_botrytis.jpg", "healthy": "healthy.jpg",
    "leaf_scorch_underwatering": "leaf_scorch_underwatering.jpg", "leaf_spot": "leaf_spot.jpg",
    "nutrient_deficiency": "nutrient_deficiency.jpg", "pests": "pests.jpg",
    "powdery_mildew": "powdery_mildew.jpg", "viral_disease": "viral_disease.jpg",
  ]

  /// The bundled photo for an article, when the app carries one.
  static func bundledPhoto(_ id: String) -> String? { bundledPhotos[id] }

  /// The server's example photo of an article, nil for the care topics that have none.
  static func photoURL(_ id: String, root: URL) -> URL? {
    photoIDs.contains(id) ? root.appendingPathComponent("guide/photo/" + id) : nil
  }

  /// The shortest query that searches (`GuideFragment`: two characters).
  static let minimumQuery = 2

  /// The search of `GuideFragment.loadItems`: a query of two or more characters matches the
  /// title, description or content of any article, in every tab, ignoring case. `text`
  /// answers a string resource in the current language. Nil when the query is too short:
  /// the screen then shows the selected tab.
  static func search(_ query: String, text: (String) -> String) -> [GuideArticle]? {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard needle.count >= minimumQuery else { return nil }
    return articles.filter { article in
      [article.titleName, article.descriptionName, article.contentName].contains { name in
        text(name).range(of: needle, options: .caseInsensitive) != nil
      }
    }
  }

  /// A text cut into pieces at every case-insensitive match of `query`, for the highlight of
  /// the search (`GuideAdapter.highlightText`). A query under two characters marks nothing.
  static func highlight(_ text: String, _ query: String) -> [(text: String, match: Bool)] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard needle.count >= minimumQuery, !text.isEmpty else { return [(text, false)] }
    var pieces = [(text: String, match: Bool)]()
    var cursor = text.startIndex
    while cursor < text.endIndex,
      let found = text.range(of: needle, options: .caseInsensitive, range: cursor..<text.endIndex)
    {
      if found.lowerBound > cursor { pieces.append((String(text[cursor..<found.lowerBound]), false)) }
      pieces.append((String(text[found]), true))
      cursor = found.upperBound
    }
    if cursor < text.endIndex { pieces.append((String(text[cursor...]), false)) }
    return pieces
  }

  /// How many recent searches are kept (`GuideFragment.MAX_RECENT_SEARCHES`).
  static let recentLimit = 5

  /// The recent searches after `query` was used: newest first, no repeats, at most five.
  static func recent(_ list: [String], adding query: String) -> [String] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= minimumQuery else { return Array(list.prefix(recentLimit)) }
    return Array(([trimmed] + list.filter { $0 != trimmed }).prefix(recentLimit))
  }
}

/// The body of a guide article cut the way `GuideContentRenderer` cuts it: an intro, then
/// sections under short upper-case headers ending in a colon ("SYMPTOMS:", "ЛЕЧЕНИЕ:").
enum GuideArticleText {
  struct Section: Equatable {
    /// Nil for the intro.
    var header: String?
    var body: String
  }

  static func sections(_ content: String) -> [Section] {
    var sections = [Section]()
    var header: String?
    var buffer = [String]()
    func flush() {
      let text = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty || header != nil { sections.append(Section(header: header, body: text)) }
      buffer = []
    }
    for line in content.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let lead = String(trimmed.prefix { $0.isLetter })
      let isHeader =
        trimmed.hasSuffix(":") && trimmed.count <= 48 && lead.count >= 3 && lead == lead.uppercased()
      if isHeader {
        flush()
        header = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces)
      } else {
        buffer.append(line)
      }
    }
    flush()
    return sections
  }

  /// One line of a section body. A bullet ("\u{2022} ") or a numbered step ("1. ") keeps its
  /// marker apart so a wrapped line hangs under its own text, as on Android.
  struct Line: Equatable {
    enum Marker: Equatable {
      case none
      case bullet
      case number(String)
    }
    var marker: Marker
    var text: String
  }

  static func lines(_ body: String) -> [Line] {
    body.components(separatedBy: "\n").map { raw in
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("\u{2022}") {
        return Line(
          marker: .bullet, text: String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
      }
      let digits = line.prefix { $0.isNumber }
      if !digits.isEmpty, digits.count <= 2 {
        let rest = line.dropFirst(digits.count)
        if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
          return Line(
            marker: .number(String(digits) + String(rest.prefix(1))),
            text: String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
      }
      return Line(marker: .none, text: line)
    }
  }

  /// A piece of article text; `link` is the in-app target of a `[label](token)` marker
  /// (`ContentLinks`): `tool:water`, `tool:light`, `tool:symptom` or `guide:<id>`.
  struct Run: Equatable {
    var text: String
    var link: String? = nil
  }

  private static let link = try? NSRegularExpression(pattern: "\\[([^\\]]+)]\\(([^)]+)\\)")

  static func runs(_ raw: String) -> [Run] {
    guard let link else { return [Run(text: raw, link: nil)] }
    var runs = [Run]()
    var cursor = raw.startIndex
    for match in link.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
      guard let whole = Range(match.range, in: raw), let label = Range(match.range(at: 1), in: raw),
        let token = Range(match.range(at: 2), in: raw)
      else { continue }
      if whole.lowerBound > cursor { runs.append(Run(text: String(raw[cursor..<whole.lowerBound]))) }
      runs.append(Run(text: String(raw[label]), link: String(raw[token])))
      cursor = whole.upperBound
    }
    if cursor < raw.endIndex { runs.append(Run(text: String(raw[cursor...]))) }
    return runs
  }
}

extension GuideTopic {
  /// The guide article this page shows: `id` is a class key or any of Android's guide ids.
  var article: GuideArticle? { GuideCatalog.article(forClass: id) }
}
