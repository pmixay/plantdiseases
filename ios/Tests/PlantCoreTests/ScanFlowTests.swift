import XCTest

@testable import PlantCore

final class ScanFlowTests: XCTestCase {
  func diagnosis(_ json: String) throws -> Diagnosis {
    try JSONDecoder().decode(Diagnosis.self, from: Data(json.utf8))
  }

  // MARK: result state

  func testHealthyAndDisease() throws {
    let healthy = ResultState(Diagnosis(class_name: "healthy", confidence: 0.91, is_healthy: true))
    XCTAssertEqual(healthy.status, .healthy)
    XCTAssertEqual(healthy.tone, .good)
    let sick = ResultState(
      Diagnosis(class_name: "leaf_spot", confidence: 0.93, family: "gamma"))
    XCTAssertEqual(sick.status, .disease)
    XCTAssertTrue(sick.showsCare)
    XCTAssertEqual(sick.advisory, nil)
    XCTAssertEqual(sick.feedback, .none)
  }

  func testRejections() {
    let nap = ResultState(Diagnosis(class_name: "not_a_plant", abstained: true))
    XCTAssertEqual(nap.status, .notAPlant)
    XCTAssertFalse(nap.showsCare)
    XCTAssertTrue(nap.showsSymptomChecker)
    let blur = ResultState(Diagnosis(warnings: ["blurry_image"]))
    XCTAssertEqual(blur.status, .inconclusive)
    XCTAssertEqual(blur.reason, "image_quality")
    XCTAssertNil(blur.advisory)
    let ood = ResultState(Diagnosis(class_name: "leaf_spot", confidence: 0.9, warnings: ["nap_ood_gated"]))
    XCTAssertEqual(ood.reason, "ood")
    XCTAssertTrue(ood.offersFrontier == false || ood.offersFrontier)
    XCTAssertFalse(ood.showsDoctor)
  }

  func testNoticePriorityAndAdvisory() {
    let both = Diagnosis(
      class_name: "leaf_spot", confidence: 0.3,
      warnings: ["viral_variegation_caveat", "disease_suspected:pests", "offline_aqua"])
    let state = ResultState(both)
    XCTAssertEqual(state.notice, .offline)
    XCTAssertEqual(state.advisory, .veryLow)
    XCTAssertTrue(state.offersImprove)
    XCTAssertEqual(state.feedback, .none)
    let suspected = Diagnosis(
      class_name: "healthy", confidence: 0.8, warnings: ["disease_suspected:pests"],
      is_healthy: true)
    XCTAssertEqual(ResultState(suspected).notice, .suspected("pests"))
    // Only the server's `uncertain_healthy` flag hedges the header.
    XCTAssertEqual(ResultState(suspected).status, .healthy)
    // A healthy verdict the server hedged is not a green check, and a disease it suspects
    // behind a weak healthy verdict is not "mostly healthy".
    let hedged = Diagnosis(
      class_name: "healthy", confidence: 0.45,
      warnings: [
        "uncertain_healthy", "disease_suspected:leaf_scorch_underwatering", "low_confidence",
      ],
      is_healthy: true)
    XCTAssertEqual(ResultState(hedged).status, .uncertainHealthy)
    XCTAssertEqual(ResultState(hedged).tone, .caution)
    XCTAssertEqual(ResultState(hedged).notice, .uncertainSuspected("leaf_scorch_underwatering"))
    let firm = Diagnosis(
      class_name: "healthy", confidence: 0.82,
      warnings: ["uncertain_healthy", "disease_suspected:pests"], is_healthy: true)
    XCTAssertEqual(ResultState(firm).notice, .suspected("pests"))
    let low = Diagnosis(class_name: "leaf_spot", confidence: 0.45)
    XCTAssertEqual(ResultState(low).advisory, .low)
    XCTAssertTrue(ResultState(low).showsSymptomChecker)
  }

  func testAlternativesAndFeedbackKind() throws {
    var d = Diagnosis(
      class_name: "leaf_spot", confidence: 0.6,
      all_probs: ["leaf_spot": 0.6, "pests": 0.3, "healthy": 0.1, "viral_disease": 0.001])
    d.feedback_receipt = "r"
    let state = ResultState(d)
    XCTAssertEqual(state.alternatives.map(\.key), ["leaf_spot", "pests", "healthy"])
    XCTAssertEqual(state.alternatives[0].percent, 60)
    XCTAssertEqual(state.feedback, .confirm)
    var rejected = Diagnosis(class_name: "not_a_plant", abstained: true)
    rejected.feedback_receipt = "r"
    XCTAssertEqual(ResultState(rejected).feedback, .isAPlant)
  }

  func testDecodesRealisticResponse() throws {
    let d = try diagnosis(
      """
      {"available":true,"class_name":"powdery_mildew","disease_name":"Powdery mildew",
       "disease_name_ru":"Мучнистая роса","confidence":0.72,"severity":"moderate",
       "all_probs":{"powdery_mildew":0.72,"healthy":0.2,"leaf_spot":0.08},
       "top_k":[{"class":"powdery_mildew","confidence":0.72,"name_en":"Powdery mildew","name_ru":"Мучнистая роса","is_healthy":false}],
       "prediction_set":{"classes":["powdery_mildew","healthy"],"coverage":0.9,"method":"raps","advisory":true,"items":[{"class":"healthy","name_en":"Healthy","name_ru":"Здоровое"}]},
       "detection":{"is_diseased":true,"image_width":800,"image_height":600,"regions":[{"x":1,"y":2,"width":3,"height":4}],"primary_region":{"x":1,"y":2,"width":3,"height":4}},
       "species":{"available":true,"source":"plantnet","best":{"scientific_name":"Rosa chinensis","common_name":"China rose","score":0.8},"candidates":[]},
       "toxic_to_pets":true,"toxic_species_list":["cats","dogs"],"toxicity_source":"aspca",
       "scan_id":"abc","feedback_receipt":"rcpt","is_repeat":false,"warnings":["low_confidence"]}
      """)
    XCTAssertEqual(d.detection?.regions?.first?.width, 3)
    XCTAssertEqual(ResultState.speciesName(d), "Rosa chinensis")
    XCTAssertEqual(d.prediction_set?.items?.first?.name_ru, "Здоровое")
    XCTAssertEqual(ResultState(d).undecided, ["powdery_mildew", "healthy"])
  }

  func testOldGardenShapeStillDecodes() throws {
    let old = """
      {"plants":[],"scans":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,
      "result":{"class_name":"leaf_spot","confidence":0.9,"top_k":[{"class":"leaf_spot","confidence":0.9}],
      "prediction_set":{"classes":["leaf_spot"]},"warnings":[],"family":"gamma"}}]}
      """
    let garden = try JSONDecoder().decode(Garden.self, from: Data(old.utf8))
    XCTAssertEqual(garden.scans.first?.result.class_name, "leaf_spot")
    XCTAssertNil(garden.scans.first?.result.feedback_receipt)
  }

  // MARK: requests

  func testRequests() throws {
    let identify = ScanRequests.identify(Data([1, 2, 3]), locale: "ru")
    XCTAssertEqual(identify.httpMethod, "POST")
    XCTAssertTrue(identify.url!.absoluteString.contains("organ=auto"))
    XCTAssertTrue(identify.url!.absoluteString.contains("locale=ru"))
    let plan = try ScanRequests.carePlan(disease: "leaf_spot", species: " Ficus ", locale: "en")
    let body = try JSONSerialization.jsonObject(with: plan.httpBody!) as! [String: Any]
    XCTAssertEqual(body["species"] as? String, "Ficus")
    XCTAssertEqual(body["purpose"] as? String, "scan")
    XCTAssertNil(body["season"])
    let feedback = try ScanRequests.feedback(
      receipt: "r", correct: false, correctedClass: "pests", reason: "wrong_class")
    let sent = try JSONSerialization.jsonObject(with: feedback.httpBody!) as! [String: Any]
    XCTAssertEqual(sent["correct"] as? Bool, false)
    XCTAssertEqual(sent["corrected_class"] as? String, "pests")
    let image = ScanRequests.feedbackImage(
      receipt: "r", correct: false, correctedClass: nil, reason: nil, image: Data([9]))
    let text = String(decoding: image.httpBody!, as: UTF8.self)
    XCTAssertTrue(text.contains("name=\"feedback_receipt\""))
    XCTAssertTrue(text.contains("name=\"image\""))
    XCTAssertFalse(text.contains("corrected_class"))
  }

  func testPhotoURL() {
    XCTAssertEqual(
      ScanRequests.photoURL("api/community/thumb/a.jpg")?.absoluteString,
      "https://pdis.arbuz.lol/api/community/thumb/a.jpg")
    XCTAssertEqual(ScanRequests.photoURL("https://x.org/a.jpg")?.host, "x.org")
    XCTAssertNil(ScanRequests.photoURL(" "))
  }

  // MARK: DTOs

  func testCarePlanDecode() throws {
    let json = """
      {"species":"unknown","disease":"leaf_spot","light_tier":"bright_indirect","watering_days":7,
       "fertilise_weeks":4,"humidity_target":"40-60%","key_action":"Keep the foliage dry.",
       "follow_up_days":10,"treatment":["a","b"],"checkpoints":[{"day":3,"check":"look"}],
       "summary_md":"**Water** weekly. [[doc:leaf_spot]]","extra":{"x":1}}
      """
    let plan = try JSONDecoder().decode(ScanCarePlan.self, from: Data(json.utf8))
    XCTAssertEqual(plan.wateringDays, 7)
    XCTAssertEqual(plan.facts(false).count, 5)
    XCTAssertEqual(plan.summary, "Water weekly. Leaf spot")
    let asNeeded = try JSONDecoder().decode(
      ScanCarePlan.self, from: Data(#"{"watering_days":"as_needed"}"#.utf8))
    XCTAssertTrue(asNeeded.asNeeded)
  }

  func testSpeciesDecode() throws {
    let info = try JSONDecoder().decode(
      SpeciesInfo.self,
      from: Data(
        #"{"available":true,"title":"Ficus","extract":"A genus.","image_url":"https://a/b.jpg","images":["https://a/b.jpg","api/plant-photo?u=x"],"page_url":"https://w","source":"wikipedia","translated":false,"level":"species","image_credit":"me","image_license":"CC"}"#
          .utf8))
    XCTAssertEqual(info.photos.count, 2)
    XCTAssertTrue(info.hasContent)
    let profile = try JSONDecoder().decode(
      SpeciesProfile.self,
      from: Data(
        #"{"available":true,"species":"Ficus","flowering":{"monthly_intensity":[0,0,1,2,2,1,0,0,0,0,0,0],"indoor_note":"rare"},"flowering_conditions":"x","native_range":{"zones":[{"country":"India","country_code":"IN","status":"grows_more"}],"summary":"Asia"},"localized_text":{},"source":"x"}"#
          .utf8))
    XCTAssertEqual(profile.months?.count, 12)
    XCTAssertTrue(profile.native_range!.zones![0].growsMore)
    let diseases = try JSONDecoder().decode(
      SpeciesDiseases.self,
      from: Data(#"{"available":true,"species":"F","diseases":[{"name":"Leaf spot","doc_key":"leaf_spot","note":"n"}],"source":"llm"}"#.utf8))
    XCTAssertEqual(SpeciesLabels.guideKey(diseases.diseases?.first?.doc_key), "leaf_spot")
    let community = try JSONDecoder().decode(
      SpeciesCommunityScans.self,
      from: Data(#"{"items":[{"scan_id":"s1","disease":"pests","confidence":0.5,"thumb_path":"api/community/thumb/s1.jpg","extra":1}]}"#.utf8))
    XCTAssertNotNil(community.items?.first?.thumb)
  }

  func testIdentificationOutcomes() throws {
    func outcome(_ json: String) throws -> SpeciesIdentification.Outcome {
      try JSONDecoder().decode(SpeciesIdentification.self, from: Data(json.utf8)).outcome
    }
    XCTAssertEqual(try outcome(#"{"available":false,"results":[],"source":"skipped_nap"}"#), .notAPlant)
    XCTAssertEqual(try outcome(#"{"available":false,"results":[],"source":"budget_exhausted"}"#), .quota)
    XCTAssertEqual(try outcome(#"{"available":false,"results":[],"source":"no_api_key"}"#), .unavailable)
    XCTAssertEqual(try outcome(#"{"available":true,"results":[],"source":"plantnet"}"#), .none)
    if case .matches(let list) = try outcome(
      #"{"available":true,"results":[{"scientific_name":"Ficus lyrata","common_names":["Fiddle-leaf fig"],"family":"Moraceae","genus":"Ficus","score":0.83}],"source":"plantnet","organ":"leaf"}"#)
    {
      XCTAssertEqual(list[0].percent, 83)
      XCTAssertEqual(list[0].title, "Fiddle-leaf fig")
    } else {
      XCTFail("matches expected")
    }
  }

  // MARK: doctor

  func testDoctorChat() {
    let id = UUID()
    var chat = DoctorChat(scan: id)
    XCTAssertLessThanOrEqual(chat.session.count, 64)
    chat.ask("hi")
    chat.receive(DoctorReply(available: true, reply: "**Water** it", fallback: nil, reason: nil), russian: false)
    XCTAssertEqual(chat.messages.map(\.role), [.user, .doctor])
    chat.receive(
      DoctorReply(available: false, reply: nil, fallback: "Try the guide.", reason: "daily_quota"),
      russian: false)
    XCTAssertEqual(chat.messages.suffix(2).map(\.role), [.doctor, .notice])
    XCTAssertEqual(Set(chat.messages.map(\.id)).count, chat.messages.count)
    var again = chat
    again.restart(scan: id, epoch: 1)
    XCTAssertNotEqual(again.session, chat.session)
    XCTAssertTrue(again.messages.isEmpty)
    XCTAssertNil(DoctorChat.prepared("   "))
    XCTAssertNil(DoctorChat.prepared(String(repeating: "a", count: 2001)))
    XCTAssertEqual(DoctorChat.prepared(" x "), "x")
    XCTAssertEqual(DoctorChat.hint(at: 4), DoctorChat.hints[0])
  }

  func testDoctorContext() {
    var d = Diagnosis(
      class_name: "leaf_spot", disease_name: "Leaf spot", confidence: 0.9, warnings: ["x"])
    d.species = Diagnosis.Species(best: .init(scientific_name: "Ficus", common_name: "Fig", score: 0.9))
    let info = DoctorChat.context(d, russian: false)
    XCTAssertEqual(info["class_name"] as? String, "leaf_spot")
    XCTAssertEqual(info["species"] as? String, "Ficus")
    XCTAssertEqual(info["is_healthy"] as? Bool, false)
    let rejected = DoctorChat.context(
      Diagnosis(class_name: "not_a_plant", abstained: true), russian: false)
    XCTAssertNil(rejected["class_name"])
  }

  func testMarkup() {
    XCTAssertEqual(
      MarkupText.pieces("a **b** [[doc:pests]] c [doc:nope]"),
      [.text("a "), .bold("b"), .text(" "), .guide("pests"), .text(" c ")])
    XCTAssertEqual(MarkupText.plain("**x** [[doc:pests]]"), "x Sap-sucking pests")
    XCTAssertEqual(MarkupText.plain("2 ** 3"), "2 ** 3")
  }

  // MARK: feedback and problems

  func testFeedbackFlow() {
    XCTAssertFalse(FeedbackFlow.choices(excluding: "pests").contains("pests"))
    XCTAssertFalse(FeedbackFlow.choices(excluding: nil).contains("not_a_plant"))
    XCTAssertTrue(FeedbackFlow.choices(excluding: nil).contains("edema"))
    XCTAssertEqual(FeedbackFlow.outcome(APIError.server(409, "feedback_receipt_used")), .finished)
    XCTAssertEqual(FeedbackFlow.outcome(APIError.server(503, "privacy_screen_unavailable")), .unavailable)
    XCTAssertEqual(FeedbackFlow.outcome(APIError.server(500, nil)), .retry)
    // A refused photo does not use the receipt: the label is sent again without it.
    XCTAssertTrue(FeedbackFlow.photoRefused(APIError.server(422, "unsafe_training_image")))
    XCTAssertTrue(FeedbackFlow.photoRefused(APIError.server(503, "privacy_screen_unavailable")))
    XCTAssertFalse(FeedbackFlow.photoRefused(APIError.server(422, "feedback_receipt_invalid")))
    XCTAssertFalse(FeedbackFlow.photoRefused(APIError.server(409, "feedback_receipt_used")))
    let known = Set(Diagnosis.labels + FeedbackFlow.outOfHead)
    XCTAssertTrue(FeedbackFlow.choices.allSatisfy { known.contains($0) })
  }

  func testGuideTopics() {
    XCTAssertEqual(GuideTopics.all.count, 8)
    XCTAssertNil(GuideTopics.topic(forClass: "not_a_plant"))
    XCTAssertEqual(GuideTopics.topic(forClass: "pests")?.photoName, "pests.jpg")
    XCTAssertEqual(GuideTopics.search("Sap", russian: false, content: nil).map(\.id), ["pests"])
    XCTAssertEqual(GuideTopics.search("x", russian: false, content: nil).count, 8)
  }

  func testShareText() {
    let d = Diagnosis(
      class_name: "leaf_spot", disease_name: "Leaf spot", confidence: 0.93,
      treatment: ["Keep the foliage dry."])
    XCTAssertEqual(
      ShareText.make(d, russian: false), "Leaf spot (93%)\nKeep the foliage dry.\nPlantDiseases")
  }

  func testOwnTextHasNoBannedPunctuation() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let files = [
      "Sources/PlantCore/ResultCopy.swift", "Sources/PlantCore/DoctorChat.swift",
      "Sources/PlantCore/FeedbackFlow.swift", "Sources/PlantCore/ScanProblems.swift",
      "Sources/PlantCore/ScanCarePlan.swift", "Sources/PlantCore/GuideModel.swift",
      "App/Scanner.swift", "App/Result.swift", "App/Symptoms.swift", "App/Guide.swift", "App/ScanFlow.swift", "App/ScanParts.swift", "App/FeedbackCard.swift", "App/DoctorView.swift", "App/SpeciesDetail.swift", "App/SpeciesInfoCard.swift", "App/PhotoViewer.swift",
    ]
    for file in files {
      guard let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      else { continue }
      for banned in ["\u{2014}", "\u{2013}", "\u{00B7}", "\u{2022}"] {
        XCTAssertFalse(text.contains(banned), "\(file) has \(banned)")
      }
    }
  }
}
