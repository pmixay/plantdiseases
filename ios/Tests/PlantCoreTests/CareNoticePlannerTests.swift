import Foundation
import XCTest

@testable import PlantCore

final class CareNoticePlannerTests: XCTestCase {
  private let c = testCalendar("America/New_York")

  private func watering(_ anchor: Date, days: Int = 1) -> Plant {
    Plant(name: "Fern", interval: days, lastWatered: anchor, wateringReminder: true)
  }

  private func reload(_ garden: Garden) throws -> Garden {
    try JSONDecoder().decode(Garden.self, from: JSONEncoder().encode(garden))
  }

  @MainActor
  func testOverlappingRefreshesFinishInOrderAndCoalesce() async {
    let queue = CareRefreshQueue()
    var writes = [String]()
    let launch = queue.request {
      writes.append("launch")
      queue.request { writes.append("superseded") }
      queue.request { writes.append("latest") }
      await Task.yield()
      writes.append("finished launch")
    }
    await launch.value
    XCTAssertEqual(writes, ["launch", "finished launch", "latest"])
    await queue.request { writes.append("foreground") }.value
    XCTAssertEqual(writes.last, "foreground")
  }

  func testFairBudgetReservesEachPlantsEarliestJobBeforeFillingGaps() {
    let now = at(c, 2026, 1, 1)
    var busy = watering(now)
    busy.reminders = (0..<70).map { _ in
      CareReminder(type: "mist", interval: 1, hour: 10, anchor: now)
    }
    let quiet = watering(now, days: 30)
    let garden = Garden(plants: [busy, quiet, Plant(name: "Off")])
    let plan = CareNoticePlanner.plan(garden, now: now, calendar: c)
    XCTAssertLessThan(CareNoticePlanner.budget, 64)
    XCTAssertEqual(plan.count, CareNoticePlanner.budget)
    XCTAssertEqual(Set(plan.map(\.id)).count, plan.count)
    XCTAssertEqual(plan.map(\.date), plan.map(\.date).sorted())
    XCTAssertEqual(plan.first?.row.source, .watering)
    XCTAssertEqual(plan.last?.plantID, quiet.id)
    XCTAssertEqual(plan.last?.date, at(c, 2026, 1, 31, 9))
    XCTAssertEqual(Set(plan.map(\.plantID)), [busy.id, quiet.id])
    XCTAssertEqual(CareNoticePlanner.plan(garden, now: now, calendar: c), plan)
  }

  func testMorePlantsThanSlotsKeepsTheSoonestPlants() {
    let now = at(c, 2026, 1, 1)
    let later = watering(now, days: 7)
    let early = (0..<CareNoticePlanner.budget).map { _ in watering(now) }
    let plan = CareNoticePlanner.plan(Garden(plants: [later] + early), now: now, calendar: c)
    XCTAssertEqual(plan.count, early.count)
    XCTAssertEqual(Set(plan.map(\.plantID)), Set(early.map(\.id)))
  }

  func testIgnoredAlertsRollForwardWithoutDriftingOrReplaying() throws {
    let anchor = at(c, 2020, 1, 1, 13)
    let garden = Garden(plants: [watering(anchor, days: 3)])
    let before = at(c, 2026, 3, 6, 8)
    let original = CareNoticePlanner.plan(garden, now: before, calendar: c)
    let ignored = try XCTUnwrap(original.dropFirst(7).first)
    let refill = CareNoticePlanner.plan(garden, now: ignored.date, calendar: c)
    XCTAssertEqual(Array(refill.prefix(original.count - 8)), Array(original.dropFirst(8)))
    XCTAssertEqual(refill.count, CareNoticePlanner.budget)
    let last = try XCTUnwrap(refill.last)
    let after = CareNoticePlanner.plan(garden, now: last.date, calendar: c)
    XCTAssertEqual(after.first?.date, c.date(byAdding: .day, value: 3, to: last.date))
  }

  func testWateringKeepsLocalTimeAcrossSpringForward() {
    let anchor = at(c, 2026, 3, 6, 11)
    var plant = watering(anchor)
    plant.wateringHour = 8
    plant.wateringMinute = 45
    let dates = CareNoticePlanner.plan(Garden(plants: [plant]), now: anchor, calendar: c)
      .prefix(3).map(\.date)
    XCTAssertEqual(dates, [7, 8, 9].map { at(c, 2026, 3, $0, 8, 45) })
    XCTAssertEqual(dates[1].timeIntervalSince(dates[0]), 23 * 3600)
  }

  func testDoneMatchesDayScreenAndSurvivesReplayAfterRestart() throws {
    let anchor = at(c, 2026, 3, 1, 11).addingTimeInterval(0.125)
    var plant = watering(anchor, days: 3)
    plant.fertilizeInterval = 3
    plant.lastFed = anchor
    plant.feedingReminder = true
    plant.reminders = [CareReminder(type: "mist", interval: 3, anchor: anchor)]
    let garden = Garden(plants: [plant])
    let now = at(c, 2026, 3, 5, 15)
    let day = CareDay(garden, date: now, today: now, calendar: c)
    let first = CareNoticePlanner.plan(garden, now: anchor, calendar: c).prefix(3)
    XCTAssertEqual(first.count, 3)
    for notice in first {
      let entry = try XCTUnwrap(day.overdueEntries.first { $0.kind == .job(notice.row.id) })
      var inApp = garden
      let undo = try XCTUnwrap(inApp.complete(entry, at: now))
      var background = try reload(garden)
      XCTAssertTrue(background.respond(to: notice.id, action: .done, now: now))
      background = try reload(background)
      XCTAssertFalse(background.respond(to: notice.id, action: .done, now: now.addingTimeInterval(5)))
      XCTAssertFalse(background.respond(to: notice.id, action: .snooze, now: now))
      XCTAssertNil(background.complete(entry, at: now))
      XCTAssertEqual(background.undoPoint(plant.id), inApp.undoPoint(plant.id))
      let updated = CareDay(background, date: now, today: now, calendar: c)
      XCTAssertEqual(updated.doneEntries.map(\.kind), [entry.kind])
      let next = CareNoticePlanner.plan(background, now: now, calendar: c)
        .first { $0.row.id == notice.row.id }
      XCTAssertEqual(next?.date, at(c, 2026, 3, 8, 9))
      background.restore(undo)
      XCTAssertEqual(background.undoPoint(plant.id), garden.undoPoint(plant.id))
      XCTAssertFalse(inApp.respond(to: notice.id, action: .done, now: now))
    }
  }

  func testSnoozeOnceAcrossDSTThenDoneRestartsOnlyThatJob() throws {
    let anchor = at(c, 2026, 3, 4)
    let plant = watering(anchor, days: 3)
    var garden = Garden(plants: [plant])
    let notice = try XCTUnwrap(CareNoticePlanner.plan(garden, now: anchor, calendar: c).first)
    let tap = at(c, 2026, 3, 7, 12)
    XCTAssertTrue(garden.respond(to: notice.id, action: .snooze, now: tap))
    garden = try reload(garden)
    XCTAssertFalse(garden.respond(to: notice.id, action: .snooze, now: tap.addingTimeInterval(10)))
    XCTAssertTrue(garden.plants[0].careLog.isEmpty)
    XCTAssertEqual(garden.plants[0].lastWatered, anchor)
    let plan = CareNoticePlanner.plan(garden, now: tap, calendar: c)
    let tomorrow = at(c, 2026, 3, 8, 13)
    XCTAssertEqual(plan.prefix(3).map(\.date), [
      tomorrow, at(c, 2026, 3, 10, 9), at(c, 2026, 3, 13, 9)
    ])
    XCTAssertEqual(CareNoticePlanner.plan(garden, now: tomorrow, calendar: c).first?.date,
                   at(c, 2026, 3, 10, 9))
    let snooze = try XCTUnwrap(plan.first)
    XCTAssertTrue(garden.respond(to: snooze.id, action: .done, now: tomorrow))
    XCTAssertFalse(garden.respond(to: notice.id, action: .done, now: tomorrow))
    XCTAssertEqual(garden.plants[0].careLog, [CareEvent(item: "watering", at: tomorrow)])
    XCTAssertEqual(CareNoticePlanner.plan(garden, now: tomorrow, calendar: c).first?.date,
                   at(c, 2026, 3, 11, 9))
  }

  func testInAppDoneCancelsPendingSnoozeAndUndoRestoresIt() throws {
    let anchor = at(c, 2026, 1, 1)
    let plant = watering(anchor, days: 4)
    var garden = Garden(plants: [plant])
    let notice = try XCTUnwrap(CareNoticePlanner.plan(garden, now: anchor, calendar: c).first)
    XCTAssertTrue(garden.respond(to: notice.id, action: .snooze, now: notice.date))
    let undo = try XCTUnwrap(garden.undoPoint(plant.id))
    garden.markWatered(plant.id, at: notice.date)
    let next = CareNoticePlanner.plan(garden, now: notice.date, calendar: c)
    XCTAssertEqual(next.first?.date, at(c, 2026, 1, 9, 9))
    garden.restore(undo)
    let restored = CareNoticePlanner.plan(garden, now: notice.date, calendar: c)
    XCTAssertEqual(restored.first?.date, at(c, 2026, 1, 6, 9))
  }

  func testDisabledDeletedAndCalendarOnlyJobsRejectBothActions() throws {
    let anchor = at(c, 2026, 1, 1)
    let job = CareReminder(type: "mist", anchor: anchor)
    var plant = Plant(name: "Fern")
    plant.reminders = [job]
    var garden = Garden(plants: [plant])
    let notice = try XCTUnwrap(CareNoticePlanner.plan(garden, now: anchor, calendar: c).first)
    for action in [CareNotice.Action.done, .snooze] {
      garden = Garden(plants: [plant])
      garden.plants[0].reminders?[0].notify = false
      XCTAssertFalse(garden.respond(to: notice.id, action: action, now: notice.date))
      garden.plants[0].reminders?[0].notify = true
      garden.plants[0].setReminder(.custom(job.id), enabled: false)
      XCTAssertFalse(garden.respond(to: notice.id, action: action, now: notice.date))
      garden.plants[0].deleteReminder(.custom(job.id))
      XCTAssertFalse(garden.respond(to: notice.id, action: action, now: notice.date))
      garden.removePlant(plant.id)
      XCTAssertFalse(garden.respond(to: notice.id, action: action, now: notice.date))
      XCTAssertTrue(CareNoticePlanner.plan(garden, now: anchor, calendar: c).isEmpty)
    }
  }

  func testMigrationRetiresBothOldFormatsAndKeepsUnrelatedRequests() throws {
    let now = at(c, 2026, 1, 1)
    let plant = watering(now)
    let plan = CareNoticePlanner.plan(Garden(plants: [plant]), now: now, calendar: c)
    let current = try XCTUnwrap(plan.first?.id)
    let old = ["watering.\(plant.id)", "care.\(plant.id).fertilize.0", "care.\(UUID()).\(UUID()).2"]
    let pending = old + ["community.answer", "care.unrelated", current]
    XCTAssertEqual(CareNoticePlanner.obsolete(pending: pending, keeping: Set(plan.map(\.id))), old)
    XCTAssertEqual(CareNoticePlanner.obsolete(pending: pending, keeping: []), old + [current])
  }

  func testOldGardenDefaultsAndEditedTimesRoundTrip() throws {
    let old = """
      {"plants":[{"id":"10522DB4-05BD-40AB-88B5-6971FDAD22F5","name":"Ivy","species":"",
       "room":"","interval":3,"lastWatered":0,"notes":"","wateringReminder":true,
       "fertilizeInterval":5,"lastFed":0,"feedingReminder":true}],"scans":[]}
      """
    var garden = try JSONDecoder().decode(Garden.self, from: Data(old.utf8))
    let utc = testCalendar()
    let now = at(utc, 2001, 1, 1)
    let defaults = CareNoticePlanner.plan(garden, now: now, calendar: utc)
    XCTAssertEqual(defaults.prefix(2).map(\.date), [at(utc, 2001, 1, 4, 9), at(utc, 2001, 1, 6, 9)])
    for row in garden.plants[0].reminderRows {
      var draft = ReminderDraft(row: row, label: { $0 })
      draft.hour = row.source == .watering ? 7 : 17
      draft.slot = row.source == .watering ? 1 : 3
      garden.plants[0].save(draft, editing: row.source, now: now)
    }
    garden = try reload(garden)
    let plant = garden.plants[0]
    XCTAssertEqual(plant.reminderRows.map(\.hour), [7, 17])
    XCTAssertEqual(plant.careJobs().map(\.minute), [15, 45])
    let edited = CareNoticePlanner.plan(garden, now: now, calendar: utc)
    XCTAssertEqual(edited.prefix(2).map(\.date), [
      at(utc, 2001, 1, 4, 7, 15), at(utc, 2001, 1, 6, 17, 45)
    ])
  }
}
