import XCTest

@testable import PlantCore

/// The care day screen, the reminder list and editor, and undo, against Android's
/// CareDayActivity, ReminderScheduleSheet and CareRepository rules.
final class CareDayEntryTests: XCTestCase {
  let c = testCalendar("Europe/Moscow")

  func testTodayListsTheLatestMissedOccurrenceUnderOverdue() {
    // Watered on 1 August every 7 days: due 8 and 15 August at 9:00. On the 16th Android's
    // today() lists one occurrence, the latest (15th), under the "Overdue" header.
    let now = at(c, 2026, 8, 16, 10)
    let garden = Garden(plants: [Plant(name: "Fern", interval: 7, lastWatered: at(c, 2026, 8, 1))])
    let day = CareDay(garden, date: now, today: now, calendar: c)
    XCTAssertEqual(day.overdueEntries.map(\.due), [at(c, 2026, 8, 15, 9)])
    XCTAssertEqual(day.pendingEntries.count, 0)
    XCTAssertEqual(day.entryCount, 1)
    XCTAssertEqual(day.state, .overdue)
    // Another day never has an overdue header; the 15th itself lists its own occurrence.
    let past = CareDay(garden, date: at(c, 2026, 8, 15), today: now, calendar: c)
    XCTAssertTrue(past.overdueEntries.isEmpty)
    XCTAssertEqual(past.pendingEntries.map(\.due), [at(c, 2026, 8, 15, 9)])
    XCTAssertEqual(past.state, .overdue)
  }

  func testDueLaterTodayIsPendingNotOverdue() {
    let morning = at(c, 2026, 8, 15, 8)
    let garden = Garden(plants: [Plant(name: "Fern", interval: 7, lastWatered: at(c, 2026, 8, 1))])
    let day = CareDay(garden, date: morning, today: morning, calendar: c)
    XCTAssertTrue(day.overdueEntries.isEmpty)
    XCTAssertEqual(day.pendingEntries.map(\.type), ["watering"])
    XCTAssertEqual(day.state, .pending)
  }

  func testEntriesCarryTheCustomNameAndTreatmentSteps() throws {
    let now = at(c, 2026, 8, 15, 8)
    var plant = Plant(name: "Fern", interval: 30, lastWatered: at(c, 2026, 8, 14, 12))
    plant.reminders = [
      CareReminder(type: "mist", label: "  Spray  ", interval: 2, hour: 18, anchor: at(c, 2026, 8, 13, 12)),
      CareReminder(type: "check", label: " ", interval: 2, hour: 19, anchor: at(c, 2026, 8, 13, 12)),
    ]
    let plan = try JSONDecoder().decode(Plan.self, from: Data(#"{"treatment":["Spray","Repeat"]}"#.utf8))
    plant.treatment = Treatment(plan, source: UUID(), started: at(c, 2026, 8, 12, 8), calendar: c)
    let day = CareDay(Garden(plants: [plant]), date: now, today: now, calendar: c)
    // The first step (12 August) is open and earlier: overdue. The second is on the 15th.
    XCTAssertEqual(day.overdueEntries.map(\.type), ["treatment"])
    XCTAssertEqual(day.overdueEntries.first?.label, "Spray")
    XCTAssertEqual(day.pendingEntries.map(\.type), ["treatment", "mist", "check"])
    XCTAssertEqual(day.pendingEntries.map(\.label), ["Repeat", "Spray", nil])
  }

  func testCompleteAndUndo() throws {
    let now = at(c, 2026, 8, 16, 10)
    var garden = Garden(plants: [Plant(name: "Fern", interval: 7, lastWatered: at(c, 2026, 8, 1))])
    let entry = try XCTUnwrap(CareDay(garden, date: now, today: now, calendar: c).overdueEntries.first)
    let undo = try XCTUnwrap(garden.complete(entry, at: now))
    let after = CareDay(garden, date: now, today: now, calendar: c)
    XCTAssertTrue(after.overdueEntries.isEmpty)
    XCTAssertEqual(after.doneEntries.map(\.type), ["watering"])
    XCTAssertTrue(after.doneEntries.allSatisfy(\.done))
    XCTAssertEqual(after.state, .done)
    // A done row changes nothing.
    XCTAssertNil(garden.complete(after.doneEntries[0], at: now))
    garden.restore(undo)
    XCTAssertEqual(garden.plants[0].lastWatered, at(c, 2026, 8, 1))
    XCTAssertNil(garden.plants[0].log)
    XCTAssertEqual(CareDay(garden, date: now, today: now, calendar: c).overdueEntries.count, 1)
  }

  func testUndoPutsBackAReminderAnchorAndAStep() throws {
    let now = at(c, 2026, 8, 15, 20)
    var plant = Plant(name: "Fern", interval: 30, lastWatered: at(c, 2026, 8, 14, 12))
    let anchor = at(c, 2026, 8, 13, 12)
    plant.reminders = [CareReminder(type: "mist", interval: 2, hour: 18, anchor: anchor)]
    let plan = try JSONDecoder().decode(Plan.self, from: Data(#"{"treatment":["Spray"]}"#.utf8))
    plant.treatment = Treatment(plan, source: UUID(), started: at(c, 2026, 8, 15, 8), calendar: c)
    var garden = Garden(plants: [plant])
    let day = CareDay(garden, date: now, today: now, calendar: c)
    let mist = try XCTUnwrap(day.pendingEntries.first { $0.type == "mist" })
    let step = try XCTUnwrap(day.pendingEntries.first { $0.type == "treatment" })
    let first = try XCTUnwrap(garden.complete(mist, at: now))
    XCTAssertEqual(garden.plants[0].reminders?[0].anchor, now)
    let second = try XCTUnwrap(garden.complete(step, at: now))
    XCTAssertEqual(garden.plants[0].treatment?.steps[0].done, true)
    garden.restore(second)
    XCTAssertEqual(garden.plants[0].treatment?.steps[0].done, false)
    garden.restore(first)
    XCTAssertEqual(garden.plants[0].reminders?[0].anchor, anchor)
  }
}

final class ReminderScheduleTests: XCTestCase {
  let c = testCalendar("Europe/Moscow")
  func label(_ key: String) -> String { "<" + key + ">" }

  func testRowsListWateringFeedingAndOwnRemindersEnabledFirst() {
    var plant = Plant(name: "Fern", interval: 5)
    plant.wateringReminder = false
    plant.fertilizeInterval = 21
    plant.feedingReminder = true
    let mist = CareReminder(type: "mist", label: " Spray ", note: " rain water ", interval: 2, hour: 18, minute: 30)
    var off = CareReminder(type: "check", interval: 3)
    off.enabled = false
    plant.reminders = [off, mist]
    let rows = plant.reminderRows
    XCTAssertEqual(rows.map(\.id), ["fertilize", mist.id.uuidString, "watering", off.id.uuidString])
    XCTAssertEqual(rows[1].label, "Spray")
    XCTAssertEqual(rows[1].description, "rain water")
    XCTAssertEqual(rows[1].icon, "mist")
    XCTAssertEqual(rows[2].interval, 5)
    XCTAssertEqual(rows[2].hour, 9)
    XCTAssertTrue(rows[2].isPlantCare)
    // A plant that does not feed has no feeding row.
    XCTAssertEqual(Plant(name: "Ivy").reminderRows.map(\.id), ["watering"])
  }

  func testTheSwitchReanchorsAReminderItTurnsOn() {
    var item = CareReminder(type: "mist", interval: 2, anchor: at(c, 2026, 1, 1))
    item.enabled = false
    item.notify = false
    var plant = Plant(name: "Fern")
    plant.reminders = [item]
    let now = at(c, 2026, 8, 1, 10)
    plant.setReminder(.custom(item.id), enabled: true, now: now)
    XCTAssertEqual(plant.reminders?[0].enabled, true)
    XCTAssertEqual(plant.reminders?[0].notify, true)
    XCTAssertEqual(plant.reminders?[0].anchor, now)
    plant.setReminder(.custom(item.id), enabled: false, now: at(c, 2026, 9, 1))
    XCTAssertEqual(plant.reminders?[0].anchor, now)
    plant.setReminder(.watering, enabled: true)
    XCTAssertEqual(plant.wateringReminder, true)
    plant.deleteReminder(.watering)
    plant.deleteReminder(.custom(item.id))
    XCTAssertEqual(plant.reminders?.count, 0)
  }

  func testANewDraftPrefillsThePresetNameAndKeepsATypedOne() {
    var draft = ReminderDraft(row: nil, label: label)
    XCTAssertEqual(draft.icon, "custom")
    XCTAssertEqual(draft.name, "<custom>")
    XCTAssertEqual(draft.interval, 7)
    XCTAssertEqual(draft.hour, 9)
    XCTAssertEqual(draft.minute, 0)
    draft.pick("mist", label: "<mist>")
    XCTAssertEqual(draft.name, "<mist>")
    draft.name = "My spray"
    draft.pick("prune", label: "<prune>")
    XCTAssertEqual(draft.name, "My spray")
    XCTAssertEqual(draft.icon, "prune")
    draft.name = "  "
    XCTAssertFalse(draft.isValid)
  }

  func testAnEditPrefillsAndClampsAsAndroid() {
    let item = CareReminder(type: "check", label: nil, note: "Look", interval: 60, hour: 18, minute: 40)
    var plant = Plant(name: "Fern")
    plant.reminders = [item]
    let row = plant.reminderRows.first { $0.id == item.id.uuidString }
    let draft = ReminderDraft(row: row, label: label)
    XCTAssertEqual(draft.name, "<check>")
    XCTAssertEqual(draft.description, "Look")
    XCTAssertEqual(draft.icon, "check")
    XCTAssertEqual(draft.interval, 30)
    XCTAssertEqual(draft.slot, 2)
  }

  func testSavingWritesTheReminderAndMergesLegacyTypes() throws {
    let now = at(c, 2026, 8, 1, 10)
    var plant = Plant(name: "Fern", interval: 7)
    var draft = ReminderDraft(row: nil, label: label)
    draft.pick("mist", label: "<mist>")
    draft.description = "  Rain water "
    draft.interval = 3
    draft.hour = 18
    draft.slot = 3
    plant.save(draft, editing: nil, now: now)
    let saved = try XCTUnwrap(plant.reminders?.first)
    XCTAssertEqual(saved.type, "mist")
    XCTAssertEqual(saved.icon, "mist")
    XCTAssertEqual(saved.label, "<mist>")
    XCTAssertEqual(saved.note, "Rain water")
    XCTAssertEqual(saved.interval, 3)
    XCTAssertEqual(saved.minute, 45)
    XCTAssertEqual(saved.anchor, now)
    // Editing keeps the type even when another icon is picked.
    var edit = ReminderDraft(row: plant.reminderRows.first { $0.id == saved.id.uuidString }, label: label)
    edit.pick("prune", label: "<prune>")
    plant.save(edit, editing: .custom(saved.id), now: now)
    XCTAssertEqual(plant.reminders?.first?.type, "mist")
    XCTAssertEqual(plant.reminders?.first?.icon, "prune")
    XCTAssertEqual(plant.reminders?.first?.iconKey, "prune")
    // A new watering reminder is the plant's watering: its interval and switch.
    var water = ReminderDraft(row: nil, label: label)
    water.pick("watering", label: "<watering>")
    water.interval = 4
    water.hour = 16
    water.slot = 3
    plant.save(water, editing: nil, now: now)
    XCTAssertEqual(plant.interval, 4)
    XCTAssertEqual(plant.wateringHour, 16)
    XCTAssertEqual(plant.wateringMinute, 45)
    XCTAssertEqual(plant.wateringReminder, true)
    XCTAssertEqual(plant.reminders?.count, 1)
    // A second health check merges into the first.
    var check = ReminderDraft(row: nil, label: label)
    check.pick("check", label: "<check>")
    plant.save(check, editing: nil, now: now)
    check.interval = 12
    plant.save(check, editing: nil, now: now)
    XCTAssertEqual(plant.reminders?.filter { $0.type == "check" }.map(\.interval), [12])
  }

  func testAReminderWrittenBeforeTheIconFieldStillDecodes() throws {
    let old = """
      {"id":"30522DB4-05BD-40AB-88B5-6971FDAD22F5","type":"mist","label":"Spray","interval":2,
       "hour":18,"minute":30,"enabled":true,"notify":true,"anchor":788918400}
      """
    let item = try JSONDecoder().decode(CareReminder.self, from: Data(old.utf8))
    XCTAssertNil(item.icon)
    XCTAssertEqual(item.iconKey, "mist")
    let again = try JSONDecoder().decode(CareReminder.self, from: JSONEncoder().encode(item))
    XCTAssertEqual(again, item)
  }

  func testNoticesCarryWhatTheAppWordsThemFrom() {
    var plant = Plant(name: "Fern", lastWatered: at(c, 2026, 8, 1, 12))
    plant.reminders = [
      CareReminder(type: "mist", label: " Spray ", note: " Rain ", interval: 2, anchor: at(c, 2026, 8, 5, 12))
    ]
    let notice = CareNoticePlanner.plan(
      Garden(plants: [plant]), now: at(c, 2026, 8, 6), calendar: c).first?.row
    XCTAssertEqual(notice?.type, "mist")
    XCTAssertEqual(notice?.label, "Spray")
    XCTAssertEqual(notice?.description, "Rain")
  }
}
