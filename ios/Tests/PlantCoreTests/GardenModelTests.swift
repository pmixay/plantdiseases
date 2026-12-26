import XCTest

@testable import PlantCore

final class GardenModelTests: XCTestCase {
  let c = testCalendar("Europe/Moscow")

  // A garden.json as the first release wrote it: none of the later optional fields.
  static let oldFile = """
    {"plants":[
      {"id":"10522DB4-05BD-40AB-88B5-6971FDAD22F5","name":"Ivy","species":"Hedera helix","room":"Kitchen",
       "interval":3,"lastWatered":788918400,"notes":"North window","wateringReminder":true,
       "treatment":{"source":"7F2C4D6E-1A2B-4C3D-8E9F-0A1B2C3D4E5F","steps":[
         {"id":"A1B2C3D4-0000-4000-8000-000000000001","text":"Remove spotted leaves","date":788961600,"done":true},
         {"id":"A1B2C3D4-0000-4000-8000-000000000002","text":"Check again","date":789220800,"done":false}]}},
      {"id":"20522DB4-05BD-40AB-88B5-6971FDAD22F5","name":"Fern","species":"","room":"","interval":7,
       "lastWatered":788918400,"notes":""}
    ],
    "scans":[
      {"id":"7F2C4D6E-1A2B-4C3D-8E9F-0A1B2C3D4E5F","date":788918400,
       "plantID":"10522DB4-05BD-40AB-88B5-6971FDAD22F5",
       "result":{"class_name":"leaf_spot","disease_name":"Leaf spot","confidence":0.8}}
    ]}
    """

  func testAFileOfTheOldShapeStillDecodes() throws {
    let garden = try JSONDecoder().decode(Garden.self, from: Data(Self.oldFile.utf8))
    XCTAssertEqual(garden.plants.map(\.name), ["Ivy", "Fern"])
    let ivy = garden.plants[0]
    XCTAssertEqual(ivy.interval, 3)
    XCTAssertEqual(ivy.wateringReminder, true)
    XCTAssertEqual(ivy.treatment?.steps.count, 2)
    XCTAssertNil(ivy.scientificName)
    XCTAssertNil(ivy.fertilizeInterval)
    XCTAssertNil(ivy.lastFed)
    XCTAssertNil(ivy.feedingReminder)
    XCTAssertNil(ivy.reminders)
    XCTAssertNil(ivy.log)
    XCTAssertNil(ivy.created)
    XCTAssertFalse(ivy.feeds)
    XCTAssertEqual(garden.scans.count, 1)
    XCTAssertEqual(garden.scans(of: ivy.id).count, 1)
    // The defaults of a plant without the new data: watering only.
    XCTAssertEqual(ivy.careJobs().map(\.id), ["watering"])
    // It encodes again with the new keys absent, so the next version of the app still reads it.
    let again = try JSONDecoder().decode(Garden.self, from: JSONEncoder().encode(garden))
    XCTAssertEqual(again.plants[1].name, "Fern")
  }

  func testNewFieldsRoundTrip() throws {
    var plant = Plant(name: "Orchid")
    plant.scientificName = "Phalaenopsis amabilis"
    plant.fertilizeInterval = 14
    plant.lastFed = Date(timeIntervalSinceReferenceDate: 1000)
    plant.feedingReminder = true
    plant.reminders = [CareReminder(type: "mist", label: nil, note: "Morning", interval: 2)]
    plant.log = [CareEvent(item: "watering", at: Date(timeIntervalSinceReferenceDate: 5))]
    plant.created = Date(timeIntervalSinceReferenceDate: 1)
    let copy = try JSONDecoder().decode(Plant.self, from: JSONEncoder().encode(plant))
    XCTAssertEqual(copy.scientificName, "Phalaenopsis amabilis")
    XCTAssertEqual(copy.fertilizeInterval, 14)
    XCTAssertEqual(copy.reminders, plant.reminders)
    XCTAssertEqual(copy.log, plant.log)
    XCTAssertEqual(copy.category, .flowering)
  }

  func testCareActionsMoveTheAnchorsAndLog() {
    var plant = Plant(name: "Fern", lastWatered: at(c, 2026, 8, 1, 10))
    plant.fertilizeInterval = 14
    plant.reminders = [CareReminder(type: "mist", interval: 2, anchor: at(c, 2026, 8, 1, 10))]
    var garden = Garden(plants: [plant])
    let id = plant.id
    let reminder = plant.reminders![0].id
    let now = at(c, 2026, 8, 10, 8)
    garden.markWatered(id, at: now)
    garden.complete(job: "fertilize", of: id, at: now)
    garden.complete(job: reminder.uuidString, of: id, at: now)
    garden.complete(job: "no-such-job", of: id, at: now)
    garden.markWatered(UUID(), at: now)
    let after = garden.plants[0]
    XCTAssertEqual(after.lastWatered, now)
    XCTAssertEqual(after.lastFed, now)
    XCTAssertEqual(after.reminders?[0].anchor, now)
    XCTAssertEqual(after.careLog.map(\.item), ["watering", "fertilize", reminder.uuidString])
    XCTAssertEqual(after.lastDone("watering"), now)
    XCTAssertEqual(
      CareQueue.epoch(after.nextFeeding(in: c)!, c), CareQueue.epoch(at(c, 2026, 8, 24), c))
  }

  func testTheLogIsCapped() {
    var garden = Garden(plants: [Plant(name: "Fern")])
    let id = garden.plants[0].id
    for i in 0..<(Garden.logLimit + 25) {
      garden.markWatered(id, at: Date(timeIntervalSince1970: Double(i)))
    }
    XCTAssertEqual(garden.plants[0].careLog.count, Garden.logLimit)
    XCTAssertEqual(garden.plants[0].careLog.first?.at, Date(timeIntervalSince1970: 25))
  }

  func testRemovingAPlantKeepsItsScansUnlinked() {
    let plant = Plant(name: "Fern")
    let scan = Scan(plantID: plant.id, result: Diagnosis(class_name: "healthy", confidence: 0.9))
    var garden = Garden(plants: [plant, Plant(name: "Ivy")], scans: [scan])
    garden.removePlant(plant.id)
    XCTAssertEqual(garden.plants.map(\.name), ["Ivy"])
    XCTAssertEqual(garden.scans.count, 1)
    XCTAssertNil(garden.scans[0].plantID)
  }

  func testSearchAndRoomGroups() {
    var a = Plant(name: "Rubber tree", species: "Ficus elastica", room: "Living room")
    a.scientificName = "Ficus elastica"
    let b = Plant(name: "Basil", species: "Базилик", room: "Kitchen")
    let d = Plant(name: "Cactus", room: "")
    let e = Plant(name: "Aloe", room: "kitchen ")
    let garden = Garden(plants: [a, b, d, e])
    XCTAssertEqual(garden.plants(matching: "").count, 4)
    XCTAssertEqual(garden.plants(matching: "  ").count, 4)
    XCTAssertEqual(garden.plants(matching: "RUBBER").map(\.name), ["Rubber tree"])
    XCTAssertEqual(garden.plants(matching: "ficus").map(\.name), ["Rubber tree"])
    XCTAssertEqual(garden.plants(matching: "базил").map(\.name), ["Basil"])
    XCTAssertEqual(Set(garden.plants(matching: "kitchen").map(\.name)), ["Basil", "Aloe"])
    XCTAssertTrue(garden.plants(matching: "zzz").isEmpty)
    // Rooms by name, the unassigned plants last.
    let groups = Garden.groups(garden.plants)
    XCTAssertEqual(groups.map(\.room), ["Kitchen", "Living room", ""])
    XCTAssertEqual(groups[0].plantIDs, [b.id, e.id])
    XCTAssertEqual(groups.last?.room, "")
    XCTAssertEqual(groups.last?.plantIDs, [d.id])
    XCTAssertEqual(groups.reduce(0) { $0 + $1.plantIDs.count }, 4)
  }

  func testNextCareIsTheSoonestJob() {
    var plant = Plant(name: "Fern", interval: 7, lastWatered: at(c, 2026, 8, 10, 12))
    plant.fertilizeInterval = 5
    plant.lastFed = at(c, 2026, 8, 10, 12)
    let now = at(c, 2026, 8, 13, 8)
    let next = plant.nextCare(now: now, calendar: c)
    XCTAssertEqual(next?.type, "fertilize")
    XCTAssertEqual(next?.days, 2)
    XCTAssertEqual(next?.reminderID, "fertilize")
    XCTAssertEqual(
      Plant(name: "Late", interval: 3, lastWatered: at(c, 2026, 8, 1)).nextCare(now: now, calendar: c)?.days,
      -9)
    XCTAssertTrue(
      Plant(name: "Late", interval: 3, lastWatered: at(c, 2026, 8, 1)).nextCare(now: now, calendar: c)!.overdue)
  }

  func testFeedingReminderDate() {
    var plant = Plant(name: "Fern", lastWatered: at(c, 2026, 8, 1, 12))
    plant.fertilizeInterval = 10
    plant.lastFed = at(c, 2026, 8, 1, 12)
    func first(_ now: Date) -> Date? {
      CareNoticePlanner.plan(Garden(plants: [plant]), now: now, calendar: c).first?.date
    }
    let start = at(c, 2026, 8, 2)
    XCTAssertNil(first(start))
    plant.feedingReminder = true
    XCTAssertEqual(first(start), at(c, 2026, 8, 11, 9))
    XCTAssertEqual(first(at(c, 2026, 9, 1)), at(c, 2026, 9, 10, 9))
    plant.fertilizeInterval = nil
    XCTAssertNil(first(start))
    plant.reminders = [
      CareReminder(type: "check", interval: 3, hour: 18, minute: 30, anchor: at(c, 2026, 8, 1, 12))
    ]
    XCTAssertEqual(first(start), at(c, 2026, 8, 4, 18, 30))
    plant.reminders?[0].enabled = false
    XCTAssertNil(first(start))
  }
}

final class CareDayTests: XCTestCase {
  let c = testCalendar("Europe/Moscow")

  func testFeedingAndRemindersJoinTheDay() {
    let today = at(c, 2026, 8, 15, 8)
    var plant = Plant(name: "Fern", interval: 30, lastWatered: at(c, 2026, 8, 14, 12))
    plant.fertilizeInterval = 7
    plant.lastFed = at(c, 2026, 8, 8, 12)
    plant.reminders = [
      CareReminder(type: "mist", interval: 2, hour: 18, anchor: at(c, 2026, 8, 13, 12)),
      CareReminder(type: "check", interval: 2, enabled: false, anchor: at(c, 2026, 8, 13, 12)),
    ]
    let garden = Garden(plants: [plant])
    let day = CareDay(garden, date: today, today: today, calendar: c)
    XCTAssertEqual(day.jobs.map(\.type), ["fertilize", "mist"])
    XCTAssertEqual(day.feeding.count, 1)
    XCTAssertEqual(day.watering.count, 0)
    XCTAssertEqual(day.state, .pending)
    XCTAssertEqual(day.openCount, 2)
    // Tomorrow only the mist reminder is left; the feeding moves with the day it is done.
    let later = CareDay(garden, date: today.addingTimeInterval(86400), today: today, calendar: c)
    XCTAssertEqual(later.jobs.count, 0)
    // At 20:00 the 18:00 reminder is overdue.
    let evening = at(c, 2026, 8, 15, 20)
    XCTAssertEqual(CareDay(garden, date: evening, today: evening, calendar: c).state, .overdue)
  }

  func testFinishedWorkShowsAsDone() {
    let today = at(c, 2026, 8, 15, 8)
    var garden = Garden(plants: [Plant(name: "Fern", interval: 7, lastWatered: at(c, 2026, 8, 1))])
    let id = garden.plants[0].id
    // Today lists the latest occurrence (15 August, 9:00), not yet due at 8:00.
    XCTAssertEqual(CareDay(garden, date: today, today: today, calendar: c).state, .pending)
    garden.markWatered(id, at: today)
    let day = CareDay(garden, date: today, today: today, calendar: c)
    XCTAssertEqual(day.state, .done)
    XCTAssertEqual(day.finished.map(\.item), ["watering"])
    XCTAssertEqual(day.finished.first?.title, "Watering")
    XCTAssertEqual(CareDay(garden, date: today, today: today, calendar: c, russian: true).finished.first?.title, "Полив")
    // Yesterday has nothing; the next watering is a week away.
    XCTAssertEqual(CareDay(garden, date: today.addingTimeInterval(-86400), today: today, calendar: c).state, .empty)
    XCTAssertEqual(CareDay(garden, date: today.addingTimeInterval(7 * 86400), today: today, calendar: c).state, .pending)
  }

  func testTheSameGardenGivesTheSameDaysInAnyZone() {
    // 23:30 UTC is already the next morning in Auckland: the day is the wall-clock day of
    // the calendar that is passed, never the phone's.
    for zone in ["UTC", "America/Los_Angeles", "Pacific/Auckland", "Asia/Kolkata"] {
      let cal = testCalendar(zone)
      let now = at(cal, 2026, 3, 29, 23, 30)
      let garden = Garden(plants: [Plant(name: "Fern", interval: 2, lastWatered: at(cal, 2026, 3, 27, 10))])
      let today = CareDay(garden, date: now, today: now, calendar: cal)
      XCTAssertEqual(today.watering.count, 1, zone)
      XCTAssertEqual(today.state, .overdue, zone)
      XCTAssertEqual(CareDay(garden, date: now.addingTimeInterval(2 * 86400), today: now, calendar: cal).state, .pending, zone)
    }
  }
}

final class HealthPresentationTests: XCTestCase {
  func health(_ points: [(Double, Float)]) -> Health {
    let now = Date(timeIntervalSince1970: 0)
    return Health(
      points.map { Health.Reading(date: now.addingTimeInterval(-$0.0 * 86400), healthy: true, confidence: $0.1) },
      now: now)
  }

  func testTrendLabelsAndDelta() {
    let rising = Health(
      [
        Health.Reading(date: Date(timeIntervalSince1970: -9 * 86400), healthy: false, confidence: 0.6),
        Health.Reading(date: Date(timeIntervalSince1970: 0), healthy: true, confidence: 0.9),
      ], now: Date(timeIntervalSince1970: 0))
    XCTAssertEqual(rising.series.count, 2)
    XCTAssertEqual(rising.delta, 50 + 45 - (50 - 30))
    XCTAssertEqual(rising.deltaDays, 9)
    XCTAssertEqual(rising.trend, .improving)
    XCTAssertEqual(rising.deltaText(russian: false), "+75% over 9 days")
    XCTAssertEqual(rising.deltaText(russian: true), "+75% за 9 дней")
    XCTAssertEqual(rising.trendLabel(russian: false), "Improving")
    let flat = health([(8, 0.9), (0, 0.9)])
    XCTAssertEqual(flat.trend, .stable)
    XCTAssertEqual(flat.trendLabel(russian: true), "Стабильно")
    let none = health([])
    XCTAssertNil(none.trend)
    XCTAssertNil(none.deltaText(russian: false))
    XCTAssertEqual(none.trendLabel(russian: false), "No history yet")
  }

  func testStatusLabels() {
    let none = health([])
    XCTAssertEqual(none.label(russian: false, scanCount: 0), "No scans yet")
    XCTAssertEqual(none.label(russian: true, scanCount: 1), "Мало свежих сканов")
    let good = health([(8, 0.9), (0, 0.9)])
    XCTAssertEqual(good.label(russian: false, scanCount: 2), "Healthy")
    XCTAssertEqual(good.label(russian: true, scanCount: 2), "Здорово")
    XCTAssertEqual(Health.needMoreScans(russian: false), "It takes 2 recent scans to show a health trend")
  }

  func testTreatmentPosition() throws {
    let plan = try JSONDecoder().decode(
      Plan.self, from: Data(#"{"treatment":["A","B"],"checkpoints":[{"day":7,"check":"C"}]}"#.utf8))
    let started = at(testCalendar(), 2026, 8, 1, 8)
    var course = try XCTUnwrap(Treatment(plan, source: UUID(), started: started, calendar: testCalendar()))
    XCTAssertEqual(course.position(russian: false), "Step 1 of 3")
    XCTAssertEqual(course.currentIndex, 0)
    course.steps[0].done = true
    XCTAssertEqual(course.position(russian: true), "Шаг 2 из 3")
    XCTAssertEqual(course.state(of: course.steps[0]), .done)
    XCTAssertEqual(course.state(of: course.steps[1], now: started.addingTimeInterval(86400 * 30)), .overdue)
    XCTAssertEqual(course.state(of: course.steps[1], now: started), .due)
    for i in course.steps.indices { course.steps[i].done = true }
    XCTAssertNil(course.currentIndex)
    XCTAssertEqual(course.position(russian: false), "Step 3 of 3")
    XCTAssertEqual(course.finishedText(russian: false), "Treatment finished: 3 of 3 steps. Scan again to confirm recovery")
  }
}

final class CareTextTests: XCTestCase {
  func testRussianPlurals() {
    XCTAssertEqual([1, 2, 5, 11, 12, 21, 22, 25, 101, 111].map { CareText.days($0, russian: true) },
      ["1 день", "2 дня", "5 дней", "11 дней", "12 дней", "21 день", "22 дня", "25 дней", "101 день", "111 дней"])
    XCTAssertEqual(CareText.days(1, russian: false), "1 day")
    XCTAssertEqual(CareText.days(0, russian: false), "0 days")
    XCTAssertEqual(CareText.tasks(1, russian: true), "1 задача")
    XCTAssertEqual(CareText.tasks(3, russian: true), "3 задачи")
    XCTAssertEqual(CareText.tasks(6, russian: true), "6 задач")
    XCTAssertEqual(CareText.plants(2, russian: true), "2 растения")
    XCTAssertEqual(CareText.scans(5, russian: true), "5 сканов")
    XCTAssertEqual(CareText.plants(1, russian: false), "1 plant")
  }

  func testDuePhrases() {
    XCTAssertEqual(CareText.due("Watering", days: 0, russian: false), "Watering today")
    XCTAssertEqual(CareText.due("Watering", days: 1, russian: false), "Watering tomorrow")
    XCTAssertEqual(CareText.due("Watering", days: 4, russian: false), "Watering in 4 days")
    XCTAssertEqual(CareText.due("Watering", days: -2, russian: false), "Watering overdue by 2 days")
    XCTAssertEqual(CareText.due("Полив", days: -2, russian: true), "Полив: просрочено на 2 дня")
    XCTAssertEqual(CareText.due("Полив", days: 5, russian: true), "Полив: через 5 дней")
    XCTAssertEqual(CareText.every(1, russian: true), "Каждый день")
    XCTAssertEqual(CareText.every(21, russian: true), "Каждые 21 день")
    XCTAssertEqual(CareText.every(3, russian: false), "Every 3 days")
    XCTAssertEqual(CareText.ago(days: 0, russian: false), "today")
    XCTAssertEqual(CareText.ago(days: 3, russian: true), "3 дня назад")
  }

  func testGreeting() {
    XCTAssertEqual(CareText.greeting(hour: 8, russian: false), "Good morning")
    XCTAssertEqual(CareText.greeting(hour: 14, russian: true), "Добрый день")
    XCTAssertEqual(CareText.greeting(hour: 20, russian: false), "Good evening")
    XCTAssertEqual(CareText.greeting(hour: 2, russian: false), "Late-night plant care")
    XCTAssertEqual(CareText.greeting(hour: 5, russian: false), "Good morning")
    XCTAssertEqual(CareText.greeting(hour: 23, russian: false), "Late-night plant care")
  }

  func testNoBannedPunctuationInGeneratedText() {
    let banned = ["\u{00B7}", "\u{2022}", "\u{2014}", "\u{2013}"]
    var texts = [String]()
    for ru in [false, true] {
      texts += ReminderPresets.all.map { $0.label(ru: ru) }
      texts += LunarCalendar.Phase.allCases.map { $0.name(ru: ru) }
      texts += LunarCalendar.Zodiac.allCases.map { $0.name(ru: ru) }
      texts += LunarCalendar.Task.allCases.map { $0.name(ru: ru) }
      texts += PlantCategory.allCases.map { $0.name(ru: ru) }
      texts += WateringType.allCases.map { $0.name(ru: ru) }
      texts += FeedingGuide.texts.values.map { ru ? $0.ru : $0.en }
      texts += (-3...5).map { CareText.due("X", days: $0, russian: ru) }
    }
    for text in texts {
      for mark in banned { XCTAssertFalse(text.contains(mark), text) }
    }
  }
}

final class CareNoticeTests: XCTestCase {
  let c = testCalendar("Europe/Moscow")

  func testFeedingAndCustomRemindersGetTheirNextOccurrences() {
    var plant = Plant(name: "Fern", lastWatered: at(c, 2026, 8, 1, 12))
    plant.fertilizeInterval = 10
    plant.lastFed = at(c, 2026, 8, 1, 12)
    plant.feedingReminder = true
    plant.reminders = [
      CareReminder(type: "mist", label: nil, note: "Use rain water", interval: 2, hour: 18, minute: 30, anchor: at(c, 2026, 8, 5, 12)),
      CareReminder(type: "check", interval: 3, notify: false, anchor: at(c, 2026, 8, 5, 12)),
      CareReminder(type: "prune", interval: 3, enabled: false, anchor: at(c, 2026, 8, 5, 12)),
    ]
    let now = at(c, 2026, 8, 6, 8)
    let notices = CareNoticePlanner.plan(Garden(plants: [plant]), now: now, calendar: c)
    let feeding = notices.filter { $0.row.source == .feeding }
    XCTAssertEqual(feeding.prefix(3).map(\.date), [
      at(c, 2026, 8, 11, 9), at(c, 2026, 8, 21, 9), at(c, 2026, 8, 31, 9)
    ])
    XCTAssertEqual(feeding.first?.title, "Fern")
    let mist = notices.filter { $0.row.type == "mist" }
    XCTAssertEqual(mist.prefix(3).map(\.date), [
      at(c, 2026, 8, 7, 18, 30), at(c, 2026, 8, 9, 18, 30), at(c, 2026, 8, 11, 18, 30)
    ])
    XCTAssertEqual(mist.first?.row.description, "Use rain water")
    XCTAssertGreaterThan(feeding.count, 3)
    XCTAssertGreaterThan(mist.count, 3)
    XCTAssertEqual(feeding.count + mist.count, notices.count)
    XCTAssertEqual(Set(notices.map(\.id)).count, notices.count)
  }

  func testDisabledAndLongOverdueFeeding() {
    var plant = Plant(name: "Fern", lastWatered: at(c, 2026, 8, 1, 12))
    plant.fertilizeInterval = 10
    let now = at(c, 2026, 8, 2)
    XCTAssertTrue(CareNoticePlanner.plan(Garden(plants: [plant]), now: now, calendar: c).isEmpty)
    plant.feedingReminder = true
    plant.lastFed = at(c, 2026, 1, 1)
    let notices = CareNoticePlanner.plan(Garden(plants: [plant]), now: now, calendar: c)
    XCTAssertEqual(notices.first?.date, at(c, 2026, 8, 9, 9))
    XCTAssertTrue(notices.allSatisfy { $0.date > now })
  }

  func testRoomChoices() {
    let choices = RoomPresets.choices(existing: ["Kitchen", " greenhouse ", "kitchen", ""], russian: false)
    XCTAssertEqual(choices.first, "greenhouse")
    XCTAssertEqual(choices.filter { $0.lowercased() == "kitchen" }.count, 1)
    XCTAssertTrue(choices.contains("Living room"))
    XCTAssertTrue(RoomPresets.choices(existing: [], russian: true).contains("Гостиная"))
  }
}

final class CareDaysSinceTests: XCTestCase {
  func testCountsCalendarDaysNotHours() {
    let c = testCalendar("Europe/Moscow")
    let now = at(c, 2026, 8, 10, 0, 30)
    XCTAssertEqual(CareText.daysSince(at(c, 2026, 8, 9, 23, 50), now: now, calendar: c), 1)
    XCTAssertEqual(CareText.daysSince(at(c, 2026, 8, 10, 0, 5), now: now, calendar: c), 0)
    XCTAssertEqual(CareText.daysSince(at(c, 2026, 8, 12, 9), now: now, calendar: c), -2)
  }
}
