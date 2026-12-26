import Foundation
import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class HomeFeedTests: XCTestCase {
  private let sample = """
    {"scope": "country", "country": "RU", "country_name_en": "Russia", "country_name_ru": "Россия",
     "region": null, "locale": "en", "source": "country", "total": 40,
     "items": [
       {"scientific": "Monstera deliciosa", "common_en": "Monstera", "common_ru": "Монстера",
        "image_url": "api/plant-photo?name=Monstera%20deliciosa&locale=en", "count": 12, "percent": 30},
       {"scientific": "Ficus elastica", "common_en": "", "common_ru": "Фикус",
        "image_url": null, "count": 0, "percent": 0}
     ],
     "top_diseases": [
       {"disease": "gray_mold_botrytis", "count": 5, "percent": 12},
       {"disease": "not_a_plant", "count": 3, "percent": 8},
       {"disease": "powdery_mildew", "count": 1, "percent": 0}
     ]}
    """

  private func bundle(_ json: String) throws -> PopularBundle {
    try JSONDecoder().decode(PopularBundle.self, from: Data(json.utf8))
  }

  func testGreetingFollowsAndroidHours() {
    XCTAssertEqual(HomeGreeting(hour: 4), .night)
    XCTAssertEqual(HomeGreeting(hour: 5), .morning)
    XCTAssertEqual(HomeGreeting(hour: 11), .morning)
    XCTAssertEqual(HomeGreeting(hour: 12), .day)
    XCTAssertEqual(HomeGreeting(hour: 17), .day)
    XCTAssertEqual(HomeGreeting(hour: 18), .evening)
    XCTAssertEqual(HomeGreeting(hour: 22), .evening)
    XCTAssertEqual(HomeGreeting(hour: 23), .night)
    XCTAssertEqual(HomeGreeting(hour: 0), .night)
  }

  func testDecodesAndBuildsTheSpeciesCarousel() throws {
    let popular = try bundle(sample)
    let cards = HomeFeed.species(popular, russian: false)
    XCTAssertEqual(cards.map(\.scientific), ["Monstera deliciosa", "Ficus elastica"])
    XCTAssertEqual(cards[0].title, "Monstera")
    XCTAssertEqual(cards[0].percent, 30)
    XCTAssertEqual(
      cards[0].imageURL?.absoluteString, "https://pdis.arbuz.lol/api/plant-photo?name=Monstera%20deliciosa&locale=en")
    // An empty common name falls back to the scientific one; a 0% share is hidden.
    XCTAssertEqual(cards[1].title, "Ficus elastica")
    XCTAssertNil(cards[1].percent)
    XCTAssertEqual(HomeFeed.species(popular, russian: true)[1].title, "Фикус")
  }

  func testFallsBackToTheBundledSpecies() throws {
    let none = HomeFeed.species(nil, russian: true)
    XCTAssertEqual(none.count, 10)
    XCTAssertEqual(none.first?.title, "Монстера")
    XCTAssertTrue(none.allSatisfy { $0.percent == nil && $0.imageURL == nil })
    let empty = try bundle(#"{"items": [], "source": "country"}"#)
    XCTAssertEqual(HomeFeed.species(empty, russian: false).first?.title, "Swiss cheese plant")
  }

  func testPlaceholderHidesShares() throws {
    var popular = try bundle(sample)
    popular.source = "placeholder"
    XCTAssertTrue(HomeFeed.species(popular, russian: false).allSatisfy { $0.percent == nil })
    XCTAssertNil(HomeFeed.share(5, source: nil))
    XCTAssertEqual(HomeFeed.share(1, source: "nearby"), 1)
  }

  func testPopularDiseasesKeepOnlyGuideArticles() throws {
    let cards = HomeFeed.diseases(try bundle(sample))
    XCTAssertEqual(cards.map(\.guideID), ["botrytis", "powdery_mildew"])
    XCTAssertEqual(cards[0].classKey, "gray_mold_botrytis")
    XCTAssertEqual(cards[0].percent, 12)
    XCTAssertNil(cards[1].percent)
    XCTAssertEqual(HomeFeed.diseases(nil), [])
  }

  func testTitleLadder() throws {
    XCTAssertEqual(HomeFeed.title(nil, russian: false), .worldwide)
    let popular = try bundle(sample)
    XCTAssertEqual(HomeFeed.title(popular, russian: false), .country("Russia"))
    XCTAssertEqual(HomeFeed.title(popular, russian: true), .country("Россия"))
    let near = try bundle(#"{"source": "nearby", "region": "Kazan", "country_name_en": "Russia"}"#)
    XCTAssertEqual(HomeFeed.title(near, russian: false), .near("Kazan"))
    let blank = try bundle(#"{"source": "nearby", "region": " ", "country_name_en": ""}"#)
    XCTAssertEqual(HomeFeed.title(blank, russian: false), .worldwide)
  }

  func testGuideCarouselMatchesAndroid() {
    XCTAssertEqual(HomeFeed.guideCards.count, 17)
    XCTAssertEqual(HomeFeed.guideCards.first?.guideID, "powdery_mildew")
    XCTAssertEqual(HomeFeed.guideCards.last?.guideID, "pests")
    XCTAssertEqual(HomeFeed.guideID(forClass: "scale"), "scale_insects")
    XCTAssertEqual(HomeFeed.guideID(forClass: "healthy"), "healthy")
    XCTAssertNil(HomeFeed.guideID(forClass: "not_a_plant"))
    XCTAssertEqual(
      HomeFeed.photoURL(guideID: "rust")?.absoluteString,
      "https://pdis.arbuz.lol/api/guide/photo/rust")
    XCTAssertNil(HomeFeed.photoURL(guideID: "repotting"))
  }

  /// Every id of the carousel is an article of Android's guide, in the same order as
  /// `GuideDataProvider` lists its disease and pest articles.
  func testGuideIDsComeFromAndroid() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: root.appendingPathComponent(
        "android/app/src/main/java/com/plantdiseases/app/data/GuideDataProvider.kt"),
      encoding: .utf8)
    var android = [String]()
    let blocks = source.components(separatedBy: "GuideItem(").dropFirst()
    for block in blocks {
      guard let idRange = block.range(of: #"id = "([a-z_]+)""#, options: .regularExpression),
        block.contains("GuideCategory.COMMON_DISEASES") || block.contains("GuideCategory.PESTS")
      else { continue }
      let id = block[idRange].replacingOccurrences(of: "id = ", with: "")
        .replacingOccurrences(of: "\"", with: "")
      android.append(id)
    }
    XCTAssertEqual(android, HomeFeed.guideIDs)
  }

  func testPopularRequest() {
    let request = HomeFeed.popular(locale: "ru")
    XCTAssertEqual(request.url?.absoluteString, "https://pdis.arbuz.lol/api/popular?locale=ru")
    XCTAssertNotEqual(request.httpMethod, "POST")
  }
}
