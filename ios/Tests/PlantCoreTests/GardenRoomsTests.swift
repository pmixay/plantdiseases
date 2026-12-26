import XCTest

@testable import PlantCore

final class GardenRoomsTests: XCTestCase {
  func testAFileWithoutRoomsJournalOrCoverStillDecodes() throws {
    let garden = try JSONDecoder().decode(Garden.self, from: Data(GardenModelTests.oldFile.utf8))
    XCTAssertNil(garden.rooms)
    XCTAssertNil(garden.plants[0].journal)
    XCTAssertNil(garden.plants[0].cover)
    XCTAssertNil(garden.plants[0].treatment?.steps[0].doneAt)
    // The room the old file wrote as text is a room of the garden.
    XCTAssertEqual(garden.roomNames, ["Kitchen"])
    XCTAssertEqual(garden.plants(inRoom: "kitchen").map(\.name), ["Ivy"])
    XCTAssertEqual(garden.plants(inRoom: nil).map(\.name), ["Fern"])
  }

  func testNewFieldsRoundTrip() throws {
    var garden = Garden()
    var plant = Plant(name: "Pothos")
    plant.cover = "cover.jpg"
    garden.plants = [plant]
    XCTAssertEqual(garden.addRoom("Office"), .success("Office"))
    garden.addJournal(.watering, text: " 200 ml ", to: plant.id, at: Date(timeIntervalSince1970: 10))
    let copy = try JSONDecoder().decode(Garden.self, from: JSONEncoder().encode(garden))
    XCTAssertEqual(copy.rooms?.map(\.name), ["Office"])
    XCTAssertEqual(copy.plants[0].cover, "cover.jpg")
    XCTAssertEqual(copy.plants[0].journal?.first?.text, "200 ml")
    XCTAssertEqual(copy.plants[0].journal?.first?.kind, .watering)
  }

  func testRoomNamesAreUniqueWithoutCase() {
    var garden = Garden()
    XCTAssertEqual(garden.addRoom("  "), .blank)
    XCTAssertEqual(garden.addRoom(" Кухня "), .success("Кухня"))
    XCTAssertEqual(garden.addRoom("кухня"), .taken)
    var plant = Plant(name: "Fern")
    plant.room = "Balcony"
    garden.plants = [plant]
    XCTAssertEqual(garden.addRoom("balcony"), .taken)
    XCTAssertEqual(garden.roomNames, ["Balcony", "Кухня"])
  }

  func testRenameMovesPlantsAndKeepsEmptyRooms() {
    var garden = Garden()
    _ = garden.addRoom("Hall")
    var a = Plant(name: "A")
    a.room = "kitchen"
    var b = Plant(name: "B")
    b.room = "Kitchen"
    garden.plants = [a, b]
    XCTAssertEqual(garden.renameRoom("Kitchen", to: "hall"), .taken)
    XCTAssertEqual(garden.renameRoom("Kitchen", to: "KITCHEN"), .success("KITCHEN"))
    XCTAssertEqual(garden.plants.map(\.room), ["KITCHEN", "KITCHEN"])
    XCTAssertEqual(garden.renameRoom("Nowhere", to: "X"), .notFound)
    XCTAssertEqual(garden.renameRoom("kitchen", to: ""), .blank)
    garden.deleteRoom("kitchen")
    XCTAssertEqual(garden.plants.map(\.room), ["", ""])
    // The empty room the owner made is still there.
    XCTAssertEqual(garden.roomNames, ["Hall"])
    XCTAssertEqual(garden.summary(ofRoom: "Hall").plantIDs, [])
  }

  func testPlantsAreNewestFirstAndCardsFollowTheSearch() {
    var garden = Garden()
    var old = Plant(name: "Old")
    old.room = "Office"
    var young = Plant(name: "Young")
    young.room = "Office"
    young.created = Date(timeIntervalSince1970: 100)
    var loose = Plant(name: "Loose")
    loose.created = Date(timeIntervalSince1970: 50)
    garden.plants = [old, young, loose]
    _ = garden.addRoom("Attic")
    XCTAssertEqual(garden.plants(inRoom: "office").map(\.name), ["Young", "Old"])
    XCTAssertEqual(garden.roomCards(matching: "").map(\.name), ["Attic", "Office", nil])
    // A room matches by its name or by a plant's name; the unassigned bucket by a plant.
    XCTAssertEqual(garden.roomCards(matching: "you").map(\.name), ["Office"])
    XCTAssertEqual(garden.roomCards(matching: "att").map(\.name), ["Attic"])
    XCTAssertEqual(garden.roomCards(matching: "LOOSE").map(\.name), [nil])
    XCTAssertTrue(garden.roomCards(matching: "zzz").isEmpty)
  }

  func testThumbnailsUseTheCoverThenTheLatestScan() {
    var garden = Garden()
    var a = Plant(name: "A")
    a.cover = "a.jpg"
    let b = Plant(name: "B")
    let c = Plant(name: "C")
    garden.plants = [a, b, c]
    let older = Scan(date: Date(timeIntervalSince1970: 1), plantID: b.id, result: Self.result("leaf_spot"))
    let newer = Scan(date: Date(timeIntervalSince1970: 2), plantID: b.id, result: Self.result("healthy"))
    garden.scans = [older, newer]
    XCTAssertEqual(garden.summary(ofRoom: nil).thumbnails, [newer.filename, "a.jpg"])
    XCTAssertEqual(garden.heroPhotos(of: b.id), [older.filename, newer.filename])
    XCTAssertEqual(garden.galleryPhotos(of: b.id), [older.filename, newer.filename])
    XCTAssertEqual(garden.heroPhotos(of: a.id), ["a.jpg"])
  }

  func testJournalEditsAndUnknownTypesReadAsNotes() {
    var garden = Garden()
    let plant = Plant(name: "A")
    garden.plants = [plant]
    garden.addJournal(.note, text: "First", to: plant.id, at: Date(timeIntervalSince1970: 1))
    garden.addJournal(.misting, text: "  ", to: plant.id, at: Date(timeIntervalSince1970: 2))
    let entries = garden.journal(of: plant.id)
    XCTAssertEqual(entries.map(\.kind), [.misting, .note])
    XCTAssertNil(entries[0].text)
    garden.updateJournal(entries[1].id, of: plant.id, text: "Changed")
    XCTAssertEqual(garden.journal(of: plant.id)[1].text, "Changed")
    garden.deleteJournal(entries[0].id, of: plant.id)
    XCTAssertEqual(garden.journal(of: plant.id).count, 1)
    XCTAssertEqual(PlantJournalEntry(type: "something_new").kind, .note)
    XCTAssertTrue(PlantJournalKind.note.needsText)
    XCTAssertFalse(PlantJournalKind.watering.needsText)
  }

  func testTreatmentStepsRememberWhenTheyWereDone() {
    var garden = Garden()
    var plant = Plant(name: "A")
    let step = Treatment.Step(text: "Spray", date: Date(timeIntervalSince1970: 0))
    plant.treatment = try? JSONDecoder().decode(
      Treatment.self,
      from: JSONEncoder().encode(TreatmentFixture(source: UUID(), steps: [step])))
    garden.plants = [plant]
    let when = Date(timeIntervalSince1970: 500)
    garden.toggle(step, for: plant.id, now: when)
    XCTAssertEqual(garden.plants[0].treatment?.steps[0].doneAt, when)
    garden.toggle(step, for: plant.id, now: when)
    XCTAssertNil(garden.plants[0].treatment?.steps[0].doneAt)
  }

  func testSmallRules() {
    let now = Date(timeIntervalSince1970: 10 * 86_400)
    XCTAssertEqual(PlantDetailRules.daysAgo(now.addingTimeInterval(-3_600), now: now), 0)
    XCTAssertEqual(PlantDetailRules.daysAgo(now.addingTimeInterval(-86_400 * 3), now: now), 3)
    XCTAssertEqual(PlantDetailRules.guideClass("bacterial_leaf_spot"), "leaf_spot")
    XCTAssertEqual(PlantDetailRules.guideClass("powdery_mildew"), "powdery_mildew")
    XCTAssertNil(PlantDetailRules.guideClass("healthy"))
    XCTAssertNil(PlantDetailRules.guideClass("pests"))
    let defaults = PlantDetailRules.scheduleDefaults(wateringDays: 5, fertiliseWeeks: 2)
    XCTAssertEqual(defaults.water, 5)
    XCTAssertEqual(defaults.feed, 14)
    XCTAssertNil(PlantDetailRules.scheduleDefaults(wateringDays: nil, fertiliseWeeks: 0).feed)
    let scans = (0..<14).map { i in
      Scan(date: Date(timeIntervalSince1970: Double(i)), result: Self.result("leaf_spot"))
    }
    let history = PlantDetailRules.progressionHistory(scans.reversed())
    XCTAssertEqual(history.count, 12)
    XCTAssertEqual(history.first?["class_name"] as? String, "leaf_spot")
  }

  func testProgressionAnswerDecodes() throws {
    let json = #"{"trend":"worsening","sparkline":[0.1,0.4,0.6],"history_length":3,"alert":true}"#
    let answer = try JSONDecoder().decode(PlantProgression.self, from: Data(json.utf8))
    XCTAssertEqual(answer.trend, "worsening")
    XCTAssertEqual(answer.sparkline?.count, 3)
    XCTAssertEqual(answer.history_length, 3)
  }

  func testCurePlanStartsOneCourseFromTheNewestDiseaseScan() throws {
    var garden = Garden()
    let plant = Plant(name: "Ivy")
    garden.plants = [plant]
    let old = Scan(date: Date(timeIntervalSince1970: 0), plantID: plant.id, result: Self.result("leaf_spot"))
    let newer = Scan(
      date: Date(timeIntervalSince1970: 100), plantID: plant.id, result: Self.result("powdery_mildew"))
    garden.scans = [old, newer]
    XCTAssertEqual(garden.latestReading(of: plant.id)?.id, newer.id)
    XCTAssertFalse(garden.shouldStartTreatment(for: plant.id, from: old))
    let served = try JSONDecoder().decode(
      ScanCarePlan.self,
      from: Data(#"{"treatment":["Remove leaves"," "],"checkpoints":[{"day":7,"check":"Look"}]}"#.utf8))
    let course = try XCTUnwrap(
      PlantDetailRules.treatment(served: served, stored: ["Stored"], source: newer.id))
    XCTAssertEqual(course.steps.map(\.text), ["Remove leaves", "Look"])
    XCTAssertTrue(garden.startTreatment(course, for: plant.id, from: newer))
    // Never twice from the same scan, even once the course is finished.
    XCTAssertFalse(garden.shouldStartTreatment(for: plant.id, from: newer))
    let fallback = PlantDetailRules.treatment(served: nil, stored: ["Stored"], source: old.id)
    XCTAssertEqual(fallback?.steps.map(\.text), ["Stored"])
    XCTAssertNil(PlantDetailRules.treatment(served: nil, stored: [], source: old.id))
    let healthy = Scan(date: Date(timeIntervalSince1970: 200), plantID: plant.id, result: Self.result("healthy"))
    garden.scans.append(healthy)
    XCTAssertFalse(garden.shouldStartTreatment(for: plant.id, from: healthy))
  }

  func testCurePlanSmallRules() throws {
    XCTAssertEqual(PlantLightTier("low_light"), .low)
    XCTAssertEqual(PlantLightTier("direct_sun"), .direct)
    XCTAssertEqual(PlantLightTier(nil), .bright)
    let result = try JSONDecoder().decode(
      Diagnosis.self, from: Data(#"{"class_name":"x","treatment":["A"],"treatment_ru":[" "]}"#.utf8))
    XCTAssertEqual(PlantDetailRules.storedTreatment(result, russian: true), ["A"])
    var garden = Garden()
    let plant = Plant(name: "A")
    garden.plants = [plant]
    garden.addJournal(.watering, text: nil, to: plant.id)
    garden.addJournal(.note, text: "Hi", to: plant.id)
    XCTAssertEqual(garden.wateringCount(of: plant.id), 1)
  }

  static func result(_ key: String) -> Diagnosis {
    // swiftlint:disable:next force_try
    try! JSONDecoder().decode(
      Diagnosis.self,
      from: Data(#"{"class_name":"\#(key)","disease_name":"\#(key)","confidence":0.8}"#.utf8))
  }
}

/// Encodes like `Treatment`, so a test can build one without a care plan.
private struct TreatmentFixture: Encodable {
  let source: UUID
  let steps: [Treatment.Step]
}
