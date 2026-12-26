import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// GET /api/popular: the community's popular species and diseases for a scope (nearby,
/// a country, or worldwide), as Android's `PopularResponse`. Every field is optional, as
/// Android decodes it with defaults.
struct PopularBundle: Decodable, Equatable {
  struct Item: Decodable, Equatable {
    var scientific: String?
    var common_en: String?
    var common_ru: String?
    var image_url: String?
    var count: Int?
    var percent: Int?
  }

  struct Disease: Decodable, Equatable {
    var disease: String?
    var count: Int?
    var percent: Int?
  }

  var scope: String?
  var country: String?
  var country_name_en: String?
  var country_name_ru: String?
  var region: String?
  var locale: String?
  var items: [Item]?
  var top_diseases: [Disease]?
  var total: Int?
  /// "nearby", "country" or "placeholder".
  var source: String?
}

/// The time-of-day greeting on Home (`HomeFragment.greeting`).
enum HomeGreeting: Equatable {
  case morning, day, evening, night

  init(hour: Int) {
    switch hour {
    case 5...11: self = .morning
    case 12...17: self = .day
    case 18...22: self = .evening
    default: self = .night
    }
  }
}

/// The title of the popular-species carousel (`HomeFragment.setPopularTitle`).
enum PopularTitle: Equatable {
  /// `home_popular_near`, with the region.
  case near(String)
  /// `home_popular_in_country`, with the country's name.
  case country(String)
  /// `home_popular_worldwide`.
  case worldwide
}

/// A card of the popular-species carousel.
struct HomeSpeciesCard: Equatable, Identifiable {
  let scientific: String
  let title: String
  /// The share of community scans, or nil when Android hides the line.
  let percent: Int?
  let imageURL: URL?
  var id: String { scientific }
}

/// A card of the two disease carousels: a guide article of Android's guide.
struct HomeDiseaseCard: Equatable, Identifiable {
  /// The Android guide id (`GuideDataProvider`), which also names the example photo.
  let guideID: String
  /// The classifier class the server named, for a popular disease; nil in the guide row.
  let classKey: String?
  let percent: Int?
  var id: String { guideID }
}

/// What Home shows, worked out from the server's popular bundle as `HomeFragment` does.
enum HomeFeed {
  /// Cards per popular carousel (the server's cap).
  static let maxCards = 10

  /// Android's bundled fallback (`SpeciesCatalog.popular`): scientific, English, Russian.
  static let fallbackSpecies: [(scientific: String, en: String, ru: String)] = [
    ("Monstera deliciosa", "Swiss cheese plant", "Монстера"),
    ("Epipremnum aureum", "Golden pothos", "Эпипремнум (потос)"),
    ("Dracaena trifasciata", "Snake plant", "Сансевиерия"),
    ("Spathiphyllum wallisii", "Peace lily", "Спатифиллум"),
    ("Zamioculcas zamiifolia", "ZZ plant", "Замиокулькас"),
    ("Ficus lyrata", "Fiddle-leaf fig", "Фикус лировидный"),
    ("Ficus elastica", "Rubber plant", "Фикус каучуконосный"),
    ("Chlorophytum comosum", "Spider plant", "Хлорофитум"),
    ("Aloe vera", "Aloe vera", "Алоэ вера"),
    ("Dracaena marginata", "Dragon tree", "Драцена окаймлённая"),
  ]

  /// The disease and pest articles of Android's guide, in its order
  /// (`DiseaseCatalog.diseaseGuideItems`): the "Guide" carousel.
  static let guideIDs = [
    "powdery_mildew", "leaf_spot", "blight", "root_rot", "leaf_mold", "viral_disease", "rust",
    "botrytis", "spider_mites", "aphids", "mealybugs", "scale_insects",
    "leaf_scorch_underwatering", "nutrient_deficiency", "edema", "sunburn_or_scorch", "pests",
  ]

  /// Class keys whose guide article has another id (`DiseaseCatalog.aliases`).
  static let aliases = [
    "gray_mold_botrytis": "botrytis",
    "leaf_spot_fungal": "leaf_spot",
    "bacterial_leaf_spot": "leaf_spot",
    "mealybug": "mealybugs",
    "scale": "scale_insects",
  ]

  /// Guide ids with an example photo on the server (`GuideDataProvider.EXAMPLE_PHOTO_KEYS`).
  static let photoIDs: Set<String> = [
    "powdery_mildew", "leaf_spot", "blight", "root_rot", "leaf_mold", "viral_disease", "rust",
    "botrytis", "spider_mites", "aphids", "mealybugs", "scale_insects",
    "leaf_scorch_underwatering", "nutrient_deficiency", "edema", "sunburn_or_scorch", "pests",
    "healthy",
  ]

  /// The guide article for a classifier class, when the guide has one.
  static func guideID(forClass key: String) -> String? {
    let id = aliases[key] ?? key
    return guideIDs.contains(id) || id == "healthy" ? id : nil
  }

  /// The example photo of a guide article (`GuideDataProvider.exampleImageUrl`).
  static func photoURL(guideID: String) -> URL? {
    guard photoIDs.contains(guideID) else { return nil }
    return API.root.appendingPathComponent("guide/photo").appendingPathComponent(guideID)
  }

  /// The "Guide" carousel: every disease and pest article.
  static var guideCards: [HomeDiseaseCard] {
    guideIDs.map { HomeDiseaseCard(guideID: $0, classKey: nil, percent: nil) }
  }

  /// "P% of community scans" only for a real scope and a share of at least 1%.
  static func share(_ percent: Int?, source: String?) -> Int? {
    guard let source, source != "placeholder", let percent, percent >= 1 else { return nil }
    return percent
  }

  static func title(_ bundle: PopularBundle?, russian: Bool) -> PopularTitle {
    let country = (russian ? bundle?.country_name_ru : bundle?.country_name_en)
      .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    let region = bundle?.region.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    if bundle?.source == "nearby", let region { return .near(region) }
    if let country { return .country(country) }
    return .worldwide
  }

  /// The species carousel: the bundle's items, or the bundled list when there are none.
  static func species(_ bundle: PopularBundle?, russian: Bool) -> [HomeSpeciesCard] {
    let items = (bundle?.items ?? []).filter { !($0.scientific ?? "").isEmpty }
    guard let bundle, !items.isEmpty else {
      return fallbackSpecies.prefix(maxCards).map {
        HomeSpeciesCard(
          scientific: $0.scientific, title: russian ? $0.ru : $0.en, percent: nil, imageURL: nil)
      }
    }
    return items.prefix(maxCards).map { item in
      let scientific = item.scientific ?? ""
      let common = (russian ? item.common_ru : item.common_en) ?? ""
      return HomeSpeciesCard(
        scientific: scientific, title: common.isEmpty ? scientific : common,
        percent: share(item.percent, source: bundle.source),
        imageURL: ScanRequests.photoURL(item.image_url))
    }
  }

  /// The popular-diseases carousel: only diseases the guide has an article for. Empty
  /// hides the section, as on Android.
  static func diseases(_ bundle: PopularBundle?) -> [HomeDiseaseCard] {
    guard let bundle else { return [] }
    return (bundle.top_diseases ?? []).prefix(maxCards).compactMap { item in
      guard let key = item.disease, let id = guideID(forClass: key) else { return nil }
      return HomeDiseaseCard(
        guideID: id, classKey: key, percent: share(item.percent, source: bundle.source))
    }
  }

  /// GET /api/popular. The iPhone app sends no location, so it gets the worldwide bundle.
  static func popular(locale: String) -> URLRequest {
    API.request("popular", query: ["locale": locale])
  }
}
