import XCTest

@testable import PlantCore

/// Android HemisphereTest, WateringHeuristicTest, PlantTypesTest, PlantCategoryClassifierTest,
/// ReminderPresetsTest and the feeding table.
final class HemisphereTests: XCTestCase {
  func testLatitudeWinsOverTimeZone() {
    XCTAssertTrue(Hemisphere.isSouthern(latitude: -33.9, timeZoneID: "Europe/Moscow"))
    XCTAssertFalse(Hemisphere.isSouthern(latitude: 55.7, timeZoneID: "Australia/Sydney"))
    XCTAssertFalse(Hemisphere.isSouthern(latitude: 0, timeZoneID: "Australia/Sydney"))
  }

  func testTimeZoneTable() {
    for zone in [
      "Australia/Perth", "Pacific/Auckland", "Africa/Johannesburg", "America/Sao_Paulo",
      "America/Argentina/Buenos_Aires", "America/Santiago", "America/Montevideo",
      "Antarctica/McMurdo",
    ] {
      XCTAssertTrue(Hemisphere.isSouthern(latitude: nil, timeZoneID: zone), zone)
    }
    for zone in ["Europe/Moscow", "America/New_York", "Asia/Tokyo", "Mars/Base", "", nil] {
      XCTAssertFalse(Hemisphere.isSouthern(latitude: nil, timeZoneID: zone), zone ?? "nil")
    }
    XCTAssertTrue(Hemisphere.isSouthern(timeZone: TimeZone(identifier: "Australia/Sydney")!))
    XCTAssertFalse(Hemisphere.isSouthern(timeZone: TimeZone(identifier: "Europe/Moscow")!))
  }

  func testMonthMirror() {
    XCTAssertEqual([1, 6, 7, 12].map(Hemisphere.mirrorMonth), [7, 12, 1, 6])
    let a = Hemisphere.mirrorRange(3...9)
    XCTAssertEqual([a.start, a.end], [9, 3])
    let b = Hemisphere.mirrorRange(4...8)
    XCTAssertEqual([b.start, b.end], [10, 2])
    let c = Hemisphere.mirrorRange(10...12)
    XCTAssertEqual([c.start, c.end], [4, 6])
    let whole = Hemisphere.mirrorRange(1...12)
    XCTAssertEqual([whole.start, whole.end], [1, 12])
  }

  func testYearRotation() {
    XCTAssertEqual(Hemisphere.rotateYear(Array(1...12)), [7, 8, 9, 10, 11, 12, 1, 2, 3, 4, 5, 6])
    XCTAssertEqual(Hemisphere.rotateYear([1, 2, 3]), [1, 2, 3])
  }

  func testCarePlanSeason() {
    for month in 1...12 { XCTAssertNil(Hemisphere.carePlanSeason(southern: false, month: month)) }
    for month in [1, 2, 3, 4, 9, 10, 11, 12] {
      XCTAssertEqual(Hemisphere.carePlanSeason(southern: true, month: month), "growing", "\(month)")
    }
    for month in [5, 6, 7, 8] {
      XCTAssertEqual(Hemisphere.carePlanSeason(southern: true, month: month), "dormant", "\(month)")
    }
    // The calendar and zone are parameters, so the phone's own are never consulted here.
    let c = testCalendar("Australia/Sydney")
    XCTAssertEqual(
      Hemisphere.carePlanSeason(
        now: at(c, 2026, 7, 10), calendar: c, timeZone: TimeZone(identifier: "Australia/Sydney")!),
      "dormant")
  }

  func testDefaultDormant() {
    let north = [10, 11, 12, 1, 2]
    for month in 1...12 {
      XCTAssertEqual(Hemisphere.defaultDormant(southern: false, month: month), north.contains(month))
      XCTAssertEqual(
        Hemisphere.defaultDormant(southern: true, month: month),
        north.contains(Hemisphere.mirrorMonth(month)))
    }
    XCTAssertTrue(Hemisphere.defaultDormant(southern: true, month: 7))
  }
}

final class WateringAdviceTests: XCTestCase {
  func est(_ d: Int, _ t: WateringType, _ l: WateringLight, _ dormant: Bool) -> WateringAdvice.Estimate {
    WateringAdvice.estimate(potDiameter: d, type: t, light: l, dormant: dormant)
  }

  func testSucculentNeedsLessWaterAndLongerIntervalThanFern() {
    let succulent = est(15, .succulent, .medium, false)
    let fern = est(15, .fern, .medium, false)
    XCTAssertLessThan(succulent.milliliters, fern.milliliters)
    XCTAssertGreaterThan(succulent.days, fern.days)
  }

  func testBiggerPotMeansMoreWaterAndAtLeastAsLong() {
    let small = est(8, .tropical, .medium, false)
    let big = est(30, .tropical, .medium, false)
    XCTAssertGreaterThan(big.milliliters, small.milliliters)
    XCTAssertGreaterThanOrEqual(big.days, small.days)
  }

  func testBrightLightShortensAndDormancyLengthens() {
    XCTAssertLessThan(est(15, .tropical, .bright, false).days, est(15, .tropical, .low, false).days)
    XCTAssertGreaterThan(est(15, .tropical, .medium, true).days, est(15, .tropical, .medium, false).days)
  }

  func testResultsStayInTheClampedRanges() {
    for d in 6...40 {
      for type in WateringType.allCases {
        for light in WateringLight.allCases {
          for dormant in [false, true] {
            let r = est(d, type, light, dormant)
            XCTAssertTrue((30...2000).contains(r.milliliters))
            XCTAssertTrue((1...30).contains(r.days))
            XCTAssertEqual(r.milliliters % 10, 0)
          }
        }
      }
    }
    let wild = est(999, .vegetable, .bright, false)
    XCTAssertLessThanOrEqual(wild.milliliters, 2000)
    XCTAssertGreaterThanOrEqual(wild.days, 1)
  }

  func testAFixedEstimate() {
    // 15 cm tropical pot, medium light, growing: soil = pi * 7.5^2 * 10.5 = 1855.6 ml,
    // 18 percent is 334 ml (rounded to 330), 6 days.
    XCTAssertEqual(est(15, .tropical, .medium, false), .init(milliliters: 330, days: 6))
  }

  func testGenusBuckets() {
    let expected: [String: WateringType] = [
      "Echeveria elegans": .succulent, "Crassula ovata": .succulent,
      "Monstera deliciosa": .tropical, "Ficus elastica": .tropical,
      "Nephrolepis exaltata": .fern, "Solanum lycopersicum": .vegetable,
      "  ECHEVERIA  agavoides": .succulent, "Quercus robur": .general, "": .general,
    ]
    for (name, type) in expected {
      XCTAssertEqual(WateringType.from(scientificName: name), type, name)
    }
  }

  func testAdaptiveSuggestion() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    // Six waterings nine days apart against a seven day interval: lengthen by one.
    let late = (0..<6).map {
      CareEvent(item: "watering", at: start.addingTimeInterval(Double($0) * 9 * 86400))
    }
    XCTAssertEqual(
      WateringAdvice.suggestion(log: late, interval: 7),
      .init(current: 7, proposed: 8, meanGapDays: 9, samples: 6))
    // Five days apart: shorten by one.
    let early = (0..<6).map {
      CareEvent(item: "watering", at: start.addingTimeInterval(Double($0) * 5 * 86400))
    }
    XCTAssertEqual(WateringAdvice.suggestion(log: early, interval: 7)?.proposed, 6)
    // On time, too few samples, other items and a clamped interval give nothing or the edge.
    let onTime = (0..<6).map {
      CareEvent(item: "watering", at: start.addingTimeInterval(Double($0) * 7 * 86400))
    }
    XCTAssertNil(WateringAdvice.suggestion(log: onTime, interval: 7))
    XCTAssertNil(WateringAdvice.suggestion(log: Array(late.prefix(4)), interval: 7))
    XCTAssertNil(
      WateringAdvice.suggestion(log: late.map { CareEvent(item: "fertilize", at: $0.at) }, interval: 7))
    // A proposal that would leave the 1 to 30 range stays at the edge: nothing to suggest.
    let rare = (0..<6).map {
      CareEvent(item: "watering", at: start.addingTimeInterval(Double($0) * 60 * 86400))
    }
    XCTAssertNil(WateringAdvice.suggestion(log: rare, interval: 30))
  }

  func testCareAdviceDecodesTheServersAnswer() throws {
    // The shape of server care_plan.generate_care_plan for purpose "species".
    let json = """
      {"species":"Ficus elastica","disease":"healthy","light_tier":"bright_indirect",
       "watering_days":10,"fertilise_weeks":4,"humidity_target":"40-60%",
       "key_action":"Monitor weekly.","follow_up_days":14,"season":"dormant",
       "season_note":"Growth slows in winter.","summary_md":"x","toxic_to_pets":true,
       "checkpoints":[{"day":7,"check":"Monthly check"}]}
      """
    let advice = try JSONDecoder().decode(CareAdvice.self, from: Data(json.utf8))
    XCTAssertEqual(advice.wateringInterval, 10)
    XCTAssertEqual(advice.feedingInterval, 28)
    XCTAssertEqual(advice.checkInterval, 5)
    XCTAssertEqual(advice.season, "dormant")
    XCTAssertFalse(advice.wateringAsNeeded)
    let asNeeded = try JSONDecoder().decode(
      CareAdvice.self, from: Data(#"{"species":"unknown","watering_days":"as_needed","fertilise_weeks":0}"#.utf8))
    XCTAssertTrue(asNeeded.wateringAsNeeded)
    XCTAssertNil(asNeeded.wateringInterval)
    XCTAssertNil(asNeeded.feedingInterval)
    XCTAssertEqual(asNeeded.checkInterval, 3)
    let bare = try JSONDecoder().decode(CareAdvice.self, from: Data("{}".utf8))
    XCTAssertNil(bare.wateringInterval)
    let long = try JSONDecoder().decode(
      CareAdvice.self, from: Data(#"{"watering_days":60,"fertilise_weeks":20}"#.utf8))
    XCTAssertEqual(long.wateringInterval, 30)
    XCTAssertEqual(long.feedingInterval, 90)
  }

  func testCareAdviceRequest() {
    let north = CareAdvice.request(species: "Ficus elastica", locale: "ru", season: nil)
    XCTAssertEqual(north["purpose"] as? String, "species")
    XCTAssertEqual(north["disease"] as? String, "healthy")
    XCTAssertNil(north["season"])
    XCTAssertEqual(
      CareAdvice.request(species: "x", locale: "en", season: "dormant")["season"] as? String, "dormant")
    XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: north))
  }
}

final class PlantCategoryTests: XCTestCase {
  func classify(_ latin: String?, _ common: String?) -> PlantCategory {
    PlantCategoryClassifier.classify(scientific: latin, common: common)
  }

  func testAndroidVectors() {
    XCTAssertEqual(classify("Solanum lycopersicum", "Tomato"), .fruiting)
    XCTAssertEqual(classify("Solanum lycopersicum", "Томат"), .fruiting)
    XCTAssertEqual(classify("Solanum tuberosum", "Potato"), .root)
    XCTAssertEqual(classify("Aloe vera", "Aloe vera"), .succulent)
    XCTAssertEqual(classify("Dracaena trifasciata", "Сансевиерия"), .succulent)
    XCTAssertEqual(classify("Spathiphyllum wallisii", "Peace lily"), .flowering)
    XCTAssertEqual(classify("Monstera deliciosa", "Swiss cheese plant"), .foliage)
    XCTAssertEqual(classify("Ocimum basilicum", "Basil"), .herb)
    XCTAssertEqual(classify("Ocimum basilicum", "Базилик"), .herb)
    XCTAssertEqual(classify("Zzyzx nonexistus", "Mystery plant"), .foliage)
    XCTAssertEqual(classify(nil, nil), .foliage)
  }

  func testRussianCommonNameAndYo() {
    XCTAssertEqual(classify(nil, "Тёщин язык"), .succulent)
    XCTAssertEqual(classify(nil, "Герань"), .flowering)
    XCTAssertEqual(PlantCategoryClassifier.normalize("Ёлка, ab 12 Fern"), ["елка", "fern"])
  }

  func testAPlantUsesItsSpeciesText() {
    var plant = Plant(name: "Cactus")
    plant.species = "Кактус"
    XCTAssertEqual(plant.category, .succulent)
    plant.scientificName = "Ficus elastica"
    XCTAssertEqual(plant.category, .foliage)
    XCTAssertEqual(plant.speciesQuery, "Ficus elastica")
  }
}

final class ReminderPresetTests: XCTestCase {
  func testCatalogue() {
    let keys = ReminderPresets.all.map(\.key)
    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertEqual(Array(keys.prefix(3)), ["watering", "fertilize", "check"])
    XCTAssertEqual(keys.last, "custom")
    XCTAssertTrue((10...14).contains(keys.count))
    XCTAssertEqual(ReminderPresets.legacy, ["watering", "check", "fertilize"])
    XCTAssertFalse(ReminderPresets.addable.contains { $0.key == "watering" || $0.key == "fertilize" })
  }

  func testFallbacksAndLabels() {
    for type in [nil, "", "no_such_type", "custom"] {
      XCTAssertEqual(ReminderPresets.preset(forType: type).key, "custom")
    }
    XCTAssertEqual(ReminderPresets.symbol(iconKey: "mist", type: "watering"), "cloud.drizzle")
    XCTAssertEqual(ReminderPresets.symbol(iconKey: nil, type: "fertilize"), "leaf")
    XCTAssertEqual(ReminderPresets.displayLabel(label: "  Misting orchids ", type: "watering", russian: false), "Misting orchids")
    for label in [nil, "", "   "] {
      XCTAssertEqual(ReminderPresets.displayLabel(label: label, type: "watering", russian: false), "Watering")
      XCTAssertEqual(ReminderPresets.displayLabel(label: label, type: "watering", russian: true), "Полив")
    }
  }
}

final class FeedingGuideTests: XCTestCase {
  func testTablesMatchAndroid() {
    let foliage = FeedingGuide.forCategory(.foliage)
    XCTAssertEqual(foliage.npk, "3-1-2")
    XCTAssertEqual(foliage.intervalDays, 28)
    XCTAssertEqual(FeedingGuide.forCategory(.succulent).dosePercent, 25)
    XCTAssertEqual(FeedingGuide.forCategory(.leafy).seasonMonths, 1...12)
    for category in PlantCategory.allCases {
      let guide = FeedingGuide.forCategory(category)
      for key in [guide.soilKey] + guide.cautionKeys + FeedingGuide.universalRuleKeys {
        XCTAssertFalse(FeedingGuide.text(key, ru: false).isEmpty, key)
        XCTAssertFalse(FeedingGuide.text(key, ru: true).isEmpty, key)
      }
    }
  }

  func testSeasonMirrorsInTheSouth() {
    let foliage = FeedingGuide.forCategory(.foliage)  // March to October
    XCTAssertTrue(foliage.isFeedingSeason(month: 6, southern: false))
    XCTAssertFalse(foliage.isFeedingSeason(month: 12, southern: false))
    // Mirrored: September to April, wrapping the year end.
    XCTAssertTrue(foliage.isFeedingSeason(month: 12, southern: true))
    XCTAssertTrue(foliage.isFeedingSeason(month: 2, southern: true))
    XCTAssertFalse(foliage.isFeedingSeason(month: 6, southern: true))
    XCTAssertEqual(foliage.seasonLabel(southern: false, ru: false), "Mar to Oct")
    XCTAssertEqual(foliage.seasonLabel(southern: true, ru: false), "Sep to Apr")
    XCTAssertEqual(FeedingGuide.forCategory(.leafy).seasonLabel(southern: false, ru: true), "Круглый год")
  }
}
