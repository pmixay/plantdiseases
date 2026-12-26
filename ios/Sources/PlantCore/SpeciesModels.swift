import Foundation

/// GET /api/species-info.
struct SpeciesInfo: Decodable, Equatable {
  var available: Bool?
  var title: String?
  var extract: String?
  var image_url: String?
  var images: [String]?
  var page_url: String?
  var source: String?
  var translated: Bool?
  var image_credit: String?
  var image_license: String?
  /// "species", or "genus" when no article exists for the exact species.
  var level: String?

  /// The photos of the gallery: the main image first, no repeats.
  var photos: [URL] {
    var seen = Set<String>()
    var list = [URL]()
    for raw in ([image_url].compactMap { $0 } + (images ?? [])) where seen.insert(raw).inserted {
      if let url = ScanRequests.photoURL(raw) { list.append(url) }
    }
    return list
  }
  var hasContent: Bool {
    available != false && (!(extract ?? "").isEmpty || !photos.isEmpty)
  }
}

/// GET /api/species-profile: flowering and native range.
struct SpeciesProfile: Decodable, Equatable {
  struct Flowering: Decodable, Equatable {
    var monthly_intensity: [Int]?
    var indoor_note: String?
  }
  struct Zone: Decodable, Equatable, Identifiable {
    var country: String?
    var country_code: String?
    var status: String?
    var id: String { (country_code ?? "") + (country ?? "") }
    var growsMore: Bool { status == "grows_more" }
  }
  struct Range: Decodable, Equatable {
    var zones: [Zone]?
    var summary: String?
  }
  var available: Bool?
  var species: String?
  var flowering: Flowering?
  var flowering_conditions: String?
  var native_range: Range?
  var source: String?

  /// Twelve levels, 0 none, 1 some, 2 peak. Nil when the server sent none or a wrong count.
  var months: [Int]? {
    guard let list = flowering?.monthly_intensity, list.count == 12 else { return nil }
    return list.map { max(0, min(2, $0)) }
  }
  var hasContent: Bool {
    available != false
      && (months?.contains { $0 > 0 } == true || !(native_range?.zones ?? []).isEmpty
        || !(native_range?.summary ?? "").isEmpty)
  }
}

/// GET /api/species-diseases: the diseases this species is known for.
struct SpeciesDiseases: Decodable, Equatable {
  struct Item: Decodable, Equatable, Identifiable {
    var name: String?
    var doc_key: String?
    var note: String?
    var id: String { (doc_key ?? "") + (name ?? "") }
  }
  var available: Bool?
  var species: String?
  var diseases: [Item]?
  var source: String?
  var reason: String?
}

/// GET /api/community/by-species.
struct SpeciesCommunityScans: Decodable, Equatable {
  struct Item: Decodable, Equatable, Identifiable {
    var scan_id: String?
    var disease: String?
    var confidence: Float?
    var thumb_path: String?
    var id: String { scan_id ?? thumb_path ?? UUID().uuidString }
    var thumb: URL? { ScanRequests.photoURL(thumb_path) }
  }
  var items: [Item]?
}

/// POST /api/identify.
struct SpeciesIdentification: Decodable, Equatable {
  struct Match: Decodable, Equatable, Identifiable {
    var scientific_name: String?
    var common_names: [String]?
    var family: String?
    var genus: String?
    var score: Float?
    var id: String { scientific_name ?? common_names?.first ?? "?" }
    var percent: Int { Int(max(0, min(1, score ?? 0)) * 100) }
    /// The common name when there is one, else the scientific name.
    var title: String { common_names?.first ?? scientific_name ?? "?" }
  }
  var available: Bool?
  var results: [Match]?
  var source: String?
  var organ: String?

  /// Why nothing came back, in one of the few cases the server names.
  enum Outcome: Equatable {
    case matches([Match])
    case notAPlant
    case none
    case unavailable
    case quota
  }
  var outcome: Outcome {
    if source == "skipped_nap" { return .notAPlant }
    if source == "quota" || source == "budget_exhausted" { return .quota }
    if available == false { return .unavailable }
    let list = (results ?? []).filter { ($0.scientific_name ?? $0.common_names?.first) != nil }
    return list.isEmpty ? .none : .matches(list)
  }
}

enum SpeciesLabels {
  static let monthsEn = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
  static let monthsRu = ["Я", "Ф", "М", "А", "М", "И", "И", "А", "С", "О", "Н", "Д"]
  static func month(_ index: Int, _ russian: Bool) -> String {
    let list = russian ? monthsRu : monthsEn
    return list.indices.contains(index) ? list[index] : ""
  }
  /// The class key of the disease a species note points to, when the guide has a page.
  static func guideKey(_ docKey: String?) -> String? {
    GuideTopics.topic(forClass: docKey)?.id
  }
}
