import XCTest

@testable import PlantCore

final class ParityTests: XCTestCase {
  func testAndroidHistories() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let csv = try String(
      contentsOf: repo.appendingPathComponent("android/app/src/test/resources/health.csv"),
      encoding: .utf8)
    let now = Date(timeIntervalSince1970: 0)
    let cases = csv.split(separator: "\n").dropFirst()
    XCTAssertEqual(cases.count, 13)
    for line in cases {
      let cols = line.split(separator: ",").map(String.init)
      let history = cols[1].split(separator: "|").map { input -> Health.Reading in
        let scan = input.split(separator: ":")
        return Health.Reading(
          date: now.addingTimeInterval(-Double(scan[0])! * 3600),
          healthy: scan[1] == "1", confidence: Float(scan[2])!)
      }
      let h = Health(
        history, now: now, active: cols[2] == "1", due: Int(cols[3])!, done: Int(cols[4])!)
      XCTAssertEqual(h.status.rawValue.uppercased(), cols[5], cols[0])
      XCTAssertEqual(h.score, Int(cols[6]), cols[0])
      XCTAssertEqual(h.delta, Int(cols[7]), cols[0])
    }
  }

  func testContract() throws {
    var probs = Dictionary(uniqueKeysWithValues: Diagnosis.labels.map { ($0, Float(0)) })
    probs["healthy"] = 0.9
    probs["leaf_spot"] = 0.1
    var result = Diagnosis(
      class_name: "healthy", disease_name: "Healthy", confidence: 0.9, all_probs: probs,
      top_k: [.init(class: "healthy", confidence: 0.9)])
    XCTAssertTrue(try result.validated().canAssign)
    XCTAssertFalse(result.offersFrontier)
    result.warnings = ["uncertain_healthy"]
    XCTAssertTrue(result.offersFrontier)
    result.warnings = ["offline_aqua"]
    XCTAssertFalse(result.offersFrontier)
    XCTAssertFalse(result.canAssign)
    result.warnings = ["nap_ood_gated"]
    XCTAssertEqual(result.reason, "ood")
    XCTAssertFalse(result.canAssign)
    result.warnings = ["blurry_image"]
    XCTAssertThrowsError(try result.validated())
    XCTAssertNoThrow(try Diagnosis(warnings: ["blurry_image"]).validated())
    result.warnings = nil
    result.confidence = 0.1
    XCTAssertThrowsError(try result.validated())
    XCTAssertThrowsError(try Diagnosis().validated())
    XCTAssertThrowsError(try Diagnosis(available: false).validated())
    XCTAssertFalse(Diagnosis(class_name: "not_a_plant").offersFrontier)
  }

  func testPhotoRequest() {
    let photo = Data([0xff, 0xd8, 0xff, 0xd9])
    let req = API.photo(photo, locale: "ru", family: "frontier")
    XCTAssertEqual(
      req.url?.absoluteString,
      "https://pdis.arbuz.lol/api/analyze?family=frontier&locale=ru&training_consent=false")
    XCTAssertNotNil(req.httpBody?.range(of: photo))
    XCTAssertNotNil(req.value(forHTTPHeaderField: "X-Idempotency-Key"))
    XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
    XCTAssertEqual(API.photo(photo, locale: "en", identify: true).url?.path, "/api/identify")
  }

  func testGardenRoundTripAndExclusion() throws {
    let plant = Plant(name: "Fern")
    let d = Diagnosis(class_name: "healthy", confidence: 0.8)
    let garden = Garden(
      plants: [plant],
      scans: [
        Scan(plantID: plant.id, result: d),
        Scan(plantID: plant.id, result: Diagnosis(class_name: "not_a_plant", confidence: 1)),
      ])
    let copy = try JSONDecoder().decode(Garden.self, from: JSONEncoder().encode(garden))
    XCTAssertEqual(copy.plants.first?.name, "Fern")
    XCTAssertEqual(copy.health(plant.id).status, .unknown)
  }
}

extension ParityTests {
  func testAndroidContent() throws {
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "android_content.py")
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", script.path]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    let content = try JSONDecoder().decode(AndroidContent.self, from: data)
    XCTAssertEqual(Set(content.cards.keys), Set(Diagnosis.labels).subtracting(["not_a_plant"]))
    XCTAssertEqual(
      content.questions.map(\.id), ["part", "symptom", "pattern", "moisture", "pests"])
    XCTAssertEqual(content.cards["leaf_spot"]?.days, 8)
    XCTAssertEqual(content.label("submit", ru: true), "Показать возможные проблемы")
    XCTAssertEqual(content.label("submit", ru: false), "See likely issues")
  }
}

extension ParityTests {
  func testIndependentCheckpointsAndHealth() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
    let start = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2025, month: 3, day: 8, hour: 22)))
    let plan = try JSONDecoder().decode(
      Plan.self,
      from: Data(
        """
        {"treatment":[" First ","","Second"], "checkpoints":[{"day":1,"check":"Check"},{"day":3,"check":"Again"},{"day":5,"check":" "}]}
        """.utf8))
    let plant = Plant(name: "Fern")
    let scans = [0, 1].map { i in
      Scan(
        date: start.addingTimeInterval(-Double(i) * 86400), plantID: plant.id,
        result: Diagnosis(class_name: "healthy", confidence: 0.9))
    }
    let course = try XCTUnwrap(
      Treatment(plan, source: scans[0].id, started: start, calendar: calendar))
    XCTAssertEqual(course.steps.map(\.text), ["First", "Check", "Second", "Again"])
    XCTAssertEqual(course.steps.map { calendar.component(.day, from: $0.date) }, [8, 9, 11, 11])
    XCTAssertTrue(course.steps.allSatisfy { calendar.component(.hour, from: $0.date) == 12 })
    var garden = Garden(plants: [plant], scans: scans)
    garden.plants[0].treatment = course
    XCTAssertEqual(garden.health(plant.id, now: start).status, .treatment)
    garden.toggle(course.steps[0], for: plant.id)
    let copy = try JSONDecoder().decode(Garden.self, from: JSONEncoder().encode(garden))
    XCTAssertEqual(copy.health(plant.id, now: start).status, .recovering)
    XCTAssertEqual(copy.health(plant.id, now: start.addingTimeInterval(86400)).status, .treatment)
    let empty = try JSONDecoder().decode(Plan.self, from: Data("{}".utf8))
    XCTAssertNil(Treatment(empty, source: scans[0].id))
  }
}

extension ParityTests {
  func testReminderIsOptInAndFollowsWatering() throws {
    let old = Data(
      """
      {"id":"10522DB4-05BD-40AB-88B5-6971FDAD22F5","name":"Ivy","species":"","room":"","interval":3,"lastWatered":0,"notes":""}
      """.utf8)
    var plant = try JSONDecoder().decode(Plant.self, from: old)
    let epoch = Date(timeIntervalSinceReferenceDate: 0)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    func first(_ now: Date) -> Date? {
      CareNoticePlanner.plan(Garden(plants: [plant]), now: now, calendar: calendar).first?.date
    }
    XCTAssertNil(first(epoch))
    XCTAssertNil(plant.treatment)
    plant.wateringReminder = true
    XCTAssertEqual(first(epoch), epoch.addingTimeInterval(81 * 3600))
    let later = epoch.addingTimeInterval(4 * 86400)
    XCTAssertEqual(first(later), epoch.addingTimeInterval(153 * 3600))
    plant.lastWatered = later
    XCTAssertEqual(first(later), later.addingTimeInterval(81 * 3600))
  }
}

extension ParityTests {
  func testCareDayIncludesOverdueWorkAndFutureMarkers() throws {
    let today = Date(timeIntervalSinceReferenceDate: 0)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let plan = try JSONDecoder().decode(Plan.self, from: Data(#"{"treatment":["Check"]}"#.utf8))
    let yesterday = today.addingTimeInterval(-86400)
    let course = try XCTUnwrap(
      Treatment(plan, source: UUID(), started: yesterday, calendar: calendar))
    var plant = Plant(name: "Fern", lastWatered: today.addingTimeInterval(-8 * 86400))
    plant.treatment = course
    var garden = Garden(plants: [plant])
    func tasks(_ offset: Int) -> CareDay {
      CareDay(
        garden, date: today.addingTimeInterval(Double(offset) * 86400), today: today,
        calendar: calendar)
    }
    XCTAssertEqual(tasks(0).state, .overdue)
    XCTAssertEqual(tasks(0).watering.count, 1)
    XCTAssertEqual(tasks(0).checks.count, 1)
    XCTAssertEqual(tasks(6).state, .pending)
    garden.plants[0].lastWatered = today
    garden.toggle(course.steps[0], for: plant.id)
    XCTAssertEqual(tasks(-1).state, .done)
    XCTAssertEqual(tasks(0).state, .empty)
    XCTAssertEqual(tasks(6).state, .empty)
    XCTAssertEqual(tasks(7).state, .pending)
  }
}
