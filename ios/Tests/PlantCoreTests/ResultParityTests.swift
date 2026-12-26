import XCTest

@testable import PlantCore

final class ResultParityTests: XCTestCase {
  private func plan(_ json: String) throws -> ScanCarePlan {
    try JSONDecoder().decode(ScanCarePlan.self, from: Data(json.utf8))
  }

  func testFullPlanDecodesAndOrdersDetails() throws {
    let p = try plan(
      """
      {"species":"Monstera deliciosa","light_tier":"low_light","watering_days":"as_needed",
       "fertilise_weeks":4,"humidity_target":"50-60%","key_action":" Remove spotted leaves. ",
       "follow_up_days":10,"light_lux_target":{"min":1000,"max":2500},
       "humidity_band":{"min":0,"max":0},"temperature_c":{"day":[18,24],"night":[15]},
       "treatment":["a"," ",""],"sanitation":["b"],"isolation":true,"red_flags":["c"],
       "checkpoints":[{"day":3,"check":"look"},{"day":7,"check":" "}],
       "placement":"Bright room","watering_method":"bottom_water","soil_mix":"",
       "season_note":"Water less in winter.","toxic_to_pets":true,
       "toxic_species_list":["cats","Dog","goats"],"toxicity_source":"db"}
      """)
    let c = CarePlanContent(p)
    XCTAssertEqual(c.watering, .asNeeded)
    XCTAssertEqual(c.light, .low)
    XCTAssertEqual(c.note, "Remove spotted leaves.")
    XCTAssertEqual(c.lux?.min, 1000)
    XCTAssertNil(c.humidityRange)
    XCTAssertEqual(c.temperatureDay?.1, 24)
    XCTAssertNil(c.temperatureNight)
    XCTAssertEqual(c.treatment, ["a"])
    XCTAssertEqual(c.checkpoints, [CarePlanContent.Checkpoint(day: 3, text: "look")])
    XCTAssertEqual(
      c.setup.map(\.label), [.placement, .fertiliseHowto, .wateringMethod])
    XCTAssertEqual(c.setup[2].value, .method(.bottomWater))
    XCTAssertTrue(c.hasDetails)
    XCTAssertTrue(SpeciesFacts.showsToxicity(p))
    XCTAssertEqual(SpeciesFacts.animals(p.toxic_species_list), [.cats, .dogs, .other("goats")])
    XCTAssertEqual(SpeciesFacts.planTips(p), ["Remove spotted leaves.", "Bright room", "bottom_water"])
  }

  func testShortPlanHasNoDetails() throws {
    let c = CarePlanContent(try plan(#"{"watering_days":7,"light_tier":"bright_indirect"}"#))
    XCTAssertEqual(c.watering, .days(7))
    XCTAssertEqual(c.humidity, "-")
    XCTAssertEqual(c.followUpDays, 14)
    XCTAssertFalse(c.hasDetails)
    XCTAssertEqual(CarePlanContent.light("direct_sun"), .direct)
    XCTAssertEqual(CarePlanContent.method("Mist daily"), .text("Mist daily"))
    XCTAssertNil(CarePlanContent.species(" Unknown "))
    XCTAssertEqual(CarePlanContent.species("Ficus"), "Ficus")
  }

  func testOfflinePlanFollowsAndroid() {
    let card = AndroidContent.Card(
      descriptionEn: "", descriptionRu: "", treatmentEn: [], treatmentRu: [], preventionEn: [],
      preventionRu: [], days: 5, follow: 7, light: "bright_indirect", humidity: "40-55%",
      actionEn: "Act", actionRu: "Делать")
    let p = ScanCarePlan(offline: card, key: "nutrient_deficiency", russian: true)
    XCTAssertEqual(p.wateringDays, 5)
    XCTAssertEqual(p.fertilise_weeks, 2)
    XCTAssertEqual(p.key_action, "Делать")
    XCTAssertEqual(ScanCarePlan(offline: card, key: "healthy", russian: false).fertilise_weeks, 4)
  }

  func testDifficulty() throws {
    XCTAssertEqual(SpeciesFacts.difficulty(nil, category: .succulent), 1)
    XCTAssertEqual(SpeciesFacts.difficulty(nil, category: .herb), 2)
    let thirsty = try plan(
      #"{"watering_days":3,"humidity_band":{"min":60,"max":80},"temperature_c":{"day":[20,24]}}"#)
    XCTAssertEqual(SpeciesFacts.difficulty(thirsty, category: .flowering), 3)
    XCTAssertEqual(SpeciesFacts.difficulty(thirsty, category: .succulent), 3)
    XCTAssertEqual(SpeciesFacts.difficulty(try plan("{}"), category: .foliage), 1)
  }

  func testGenusExtract() {
    var info = SpeciesInfo(title: "Ficus", extract: " A genus. ")
    XCTAssertEqual(SpeciesFacts.extract(info), .plain("A genus."))
    info.level = "genus"
    XCTAssertEqual(SpeciesFacts.extract(info), .genus("A genus.", title: "Ficus"))
    info.extract = ""
    XCTAssertNil(SpeciesFacts.extract(info))
  }

  func testVerdictHelpers() {
    var d = Diagnosis(class_name: "leaf_spot", disease_name: "Leaf spot", confidence: 0.9)
    XCTAssertEqual(ResultVerdict.classKey(d), "leaf_spot")
    XCTAssertEqual(ResultVerdict.suggestedPlantName(d, russian: false), "Leaf spot")
    d.species = Diagnosis.Species(
      best: Diagnosis.Species.Match(scientific_name: "Ficus", common_name: "Rubber plant", score: 0.456))
    XCTAssertEqual(ResultVerdict.suggestedPlantName(d, russian: false), "Rubber plant")
    XCTAssertEqual(ResultVerdict.speciesPercent(d), 45)
    d.warnings = ["blurry_image"]
    XCTAssertNil(ResultVerdict.classKey(d))
  }

  func testDoctorTranscript() throws {
    var t = DoctorTranscript()
    t.add("user", "Hi", at: Date(timeIntervalSince1970: 0))
    t.add("bot", "Hello", at: Date(timeIntervalSince1970: 60))
    let copy = try JSONDecoder().decode(
      DoctorTranscript.self, from: JSONEncoder().encode(t))
    XCTAssertEqual(copy, t)
    t.clear()
    XCTAssertTrue(t.entries.isEmpty)
    XCTAssertEqual(t.epoch, 1)
    for i in 0..<(DoctorTranscript.limit + 5) { t.add("user", String(i)) }
    XCTAssertEqual(t.entries.count, DoctorTranscript.limit)
    XCTAssertEqual(t.entries.first?.text, "5")
    XCTAssertEqual(DoctorTranscript.failure(reason: "session_turn_cap"), .turnCap)
    XCTAssertEqual(DoctorTranscript.failure(reason: "empty_message"), .rejected)
    XCTAssertEqual(DoctorTranscript.failure(reason: nil), .unavailable)
    XCTAssertEqual(DoctorTranscript.failure(error: URLError(.timedOut)), .timeout)
    XCTAssertEqual(DoctorTranscript.failure(error: APIError.server(429)), .rateLimit)
    XCTAssertEqual(DoctorTranscript.failure(error: APIError.invalid), .generic)
  }

  /// The species page reads these Android resources by computed name.
  func testComputedResourceNamesExist() throws {
    let strings = try GeneratedResources.strings()
    for category in PlantCategory.allCases {
      XCTAssertNotNil(strings.en.arrays[SpeciesFacts.tipsArray(category)], "\(category)")
      let guide = FeedingGuide.forCategory(category)
      for key in [guide.soilKey] + guide.cautionKeys {
        XCTAssertNotNil(strings.en.strings[key], key)
      }
    }
    for key in FeedingGuide.universalRuleKeys {
      XCTAssertNotNil(strings.en.strings[key], key)
    }
    // The feedback card and its correction sheet name every class and reason this way.
    for key in FeedbackFlow.choices {
      XCTAssertNotNil(strings.en.strings[FeedbackFlow.classLabel(key)], key)
    }
    for item in FeedbackFlow.reasons {
      XCTAssertNotNil(strings.en.strings[FeedbackFlow.reasonLabel(item.key)], item.key)
    }
  }
}
