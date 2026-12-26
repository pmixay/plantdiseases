import XCTest

@testable import PlantCore

/// Fixed zones, never `.current`: the container runs in UTC, phones do not.
func testCalendar(_ zone: String = "UTC") -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: zone)!
  return calendar
}

func at(
  _ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0
) -> Date {
  calendar.date(
    from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

final class CareScheduleTests: XCTestCase {
  // Android CareScheduleTest.
  func testOverdueNeedsTheMomentToHavePassed() {
    let now = Date(timeIntervalSince1970: 100 * 86400)
    XCTAssertFalse(CareSchedule.isOverdue(now.addingTimeInterval(43200), now: now))
    XCTAssertTrue(CareSchedule.isOverdue(now.addingTimeInterval(-1), now: now))
    XCTAssertTrue(CareSchedule.isOverdue(now, now: now))
    XCTAssertFalse(CareSchedule.isOverdue(now.addingTimeInterval(1), now: now))
  }

  func testInitialDelay() {
    for zone in ["UTC", "America/New_York", "Europe/Moscow"] {
      let c = testCalendar(zone)
      XCTAssertEqual(
        CareSchedule.initialDelay(hour: 9, minute: 30, now: at(c, 2026, 6, 10, 8), calendar: c),
        90 * 60, zone)
      XCTAssertEqual(
        CareSchedule.initialDelay(hour: 9, minute: 0, now: at(c, 2026, 6, 10, 10), calendar: c),
        23 * 3600, zone)
      XCTAssertEqual(
        CareSchedule.initialDelay(hour: 9, minute: 0, now: at(c, 2026, 6, 10, 9), calendar: c),
        86400, zone)
    }
  }

  func testDelayAfterCare() {
    let c = testCalendar("Europe/Moscow")
    // Watered at 10:00 with a 3 day 9:00 reminder: 3 days minus one hour.
    XCTAssertEqual(
      CareSchedule.delayAfterCare(
        hour: 9, minute: 0, intervalDays: 3, now: at(c, 2026, 6, 10, 10), calendar: c),
      3 * 86400 - 3600)
    // At 8:00 with a 1 day reminder it is tomorrow 9:00, not today's.
    XCTAssertEqual(
      CareSchedule.delayAfterCare(
        hour: 9, minute: 0, intervalDays: 1, now: at(c, 2026, 6, 10, 8), calendar: c),
      86400 + 3600)
    // A non-positive interval counts as one day.
    let delay = CareSchedule.delayAfterCare(
      hour: 9, minute: 0, intervalDays: 0, now: at(c, 2026, 6, 10, 12), calendar: c)
    XCTAssertGreaterThan(delay, 0)
    XCTAssertLessThanOrEqual(delay, 2 * 86400)
  }

  func testDueTimeKeepsWallClockAcrossDaylightSaving() {
    let c = testCalendar("America/New_York")
    let anchor = at(c, 2026, 3, 7, 10)
    let due = CareSchedule.scheduledDueAt(
      anchor: anchor, intervalDays: 2, hour: 9, minute: 30, calendar: c)
    let parts = c.dateComponents([.day, .hour, .minute], from: due)
    XCTAssertEqual(parts.day, 9)
    XCTAssertEqual(parts.hour, 9)
    XCTAssertEqual(parts.minute, 30)
    XCTAssertEqual(
      CareSchedule.delayAfterCare(hour: 9, minute: 30, intervalDays: 2, now: anchor, calendar: c),
      due.timeIntervalSince(anchor))
  }

  func testImminentAlertStaysPutAndDailySnoozeDoesNotDuplicateTomorrow() throws {
    let c = testCalendar()
    let plant = Plant(name: "Ivy", interval: 1, lastWatered: at(c, 2026, 6, 9), wateringReminder: true)
    var garden = Garden(plants: [plant])
    let now = at(c, 2026, 6, 10, 9)
    let before = CareNoticePlanner.plan(garden, now: now.addingTimeInterval(-15), calendar: c)
    let firing = try XCTUnwrap(before.first)
    XCTAssertEqual(firing.date, now)
    XCTAssertTrue(garden.respond(to: firing.id, action: .snooze, now: now))
    let after = CareNoticePlanner.plan(garden, now: now, calendar: c)
    XCTAssertEqual(after.first?.date, at(c, 2026, 6, 11, 9))
    XCTAssertEqual(Array(after.dropLast()), Array(before.dropFirst()))
    XCTAssertEqual(Set(after.map(\.id)).count, after.count)
  }
}

final class CivilDateTests: XCTestCase {
  func testEpochDayRoundTrip() {
    XCTAssertEqual(CivilDate(year: 1970, month: 1, day: 1).epochDay, 0)
    XCTAssertEqual(CivilDate(year: 2026, month: 8, day: 15).epochDay, 20680)
    var date = CivilDate(year: 2019, month: 12, day: 25)
    for _ in 0..<2000 {
      XCTAssertEqual(CivilDate(epochDay: date.epochDay), date)
      date = date.plusDays(1)
    }
    XCTAssertEqual(CivilDate(year: 2024, month: 2, day: 28).plusDays(2), CivilDate(year: 2024, month: 3, day: 1))
    XCTAssertEqual(CivilDate(year: 1969, month: 12, day: 31).epochDay, -1)
  }

  func testWeekdayAndLengths() {
    XCTAssertEqual(CivilDate(year: 2026, month: 8, day: 15).weekday, 6)  // a Saturday
    XCTAssertEqual(CivilDate(year: 1970, month: 1, day: 1).weekday, 4)  // a Thursday
    XCTAssertEqual(CivilDate(year: 2024, month: 2, day: 1).lengthOfMonth, 29)
    XCTAssertEqual(CivilDate(year: 2100, month: 2, day: 1).lengthOfMonth, 28)
    XCTAssertEqual(YearMonth(year: 2026, month: 12).plusMonths(1), YearMonth(year: 2027, month: 1))
    XCTAssertEqual(YearMonth(year: 2026, month: 1).plusMonths(-1), YearMonth(year: 2025, month: 12))
  }

  func testDateInZoneUsesTheWallClock() {
    let moscow = testCalendar("Europe/Moscow")
    // 2026-08-15 00:30 in Moscow is still 14 August in UTC.
    let date = at(moscow, 2026, 8, 15, 0, 30)
    XCTAssertEqual(CivilDate(date, calendar: moscow), CivilDate(year: 2026, month: 8, day: 15))
    XCTAssertEqual(CivilDate(date, calendar: testCalendar("UTC")), CivilDate(year: 2026, month: 8, day: 14))
  }
}

/// Android CareQueueTest, the recurring-reminder cases.
final class CareQueueTests: XCTestCase {
  let c = testCalendar("Europe/Moscow")
  let plant = UUID()

  func watering(_ anchor: Date, interval: Int = 7, hour: Int = 9, id: String = "1")
    -> CareQueue.Reminder
  {
    CareQueue.Reminder(
      id: id, plantID: plant, type: "watering", title: "Water", intervalDays: interval,
      hour: hour, minute: 0, enabled: true, anchor: anchor)
  }

  func testSevenDayReminderAnchoredTenDaysAgo() {
    let now = at(c, 2026, 8, 15, 9)
    let anchor = now.addingTimeInterval(-10 * 86400)
    let tasks = CareQueue.project(
      [watering(anchor)], from: now.addingTimeInterval(-11 * 86400),
      to: now.addingTimeInterval(5 * 86400), calendar: c)
    XCTAssertEqual(tasks.count, 2)
    let sorted = tasks.sorted { $0.dueAt < $1.dueAt }
    XCTAssertEqual(sorted[0].status, .pending)
    XCTAssertLessThan(sorted[0].dueAt, now)
    XCTAssertGreaterThan(sorted[1].dueAt, now)
    XCTAssertEqual(c.component(.hour, from: sorted[0].dueAt), 9)
  }

  func testAnchorMovedToTodayPushesNextOccurrenceOut() {
    let now = at(c, 2026, 8, 15, 9)
    let from = now.addingTimeInterval(-86400)
    let to = now.addingTimeInterval(10 * 86400)
    let before = CareQueue.project(
      [watering(now.addingTimeInterval(-7 * 86400))], from: from, to: to, calendar: c)
    let after = CareQueue.project([watering(now)], from: from, to: to, calendar: c)
    XCTAssertTrue(before.map(\.dueAt).contains(now))
    XCTAssertTrue(after.map(\.dueAt).contains(now.addingTimeInterval(7 * 86400)))
    XCTAssertFalse(after.map(\.dueAt).contains(now))
  }

  func testDayWithADoneEventRendersDone() {
    let now = at(c, 2026, 8, 15, 12)
    let reminder = watering(now.addingTimeInterval(-7 * 86400))
    let today = CareQueue.epochDay(of: at(c, 2026, 8, 15), calendar: c)
    let from = now.addingTimeInterval(-86400)
    let to = now.addingTimeInterval(86400)
    let tasks = CareQueue.project(
      [reminder], done: [.init(plantID: plant, reminderID: "1", epochDay: today)], from: from,
      to: to, calendar: c)
    let todays = tasks.first { abs($0.dueAt.timeIntervalSince(now)) <= 12 * 3600 }
    XCTAssertEqual(todays?.status, .done)
    let summary = CareQueue.monthSummary(tasks, from: from, to: to, now: now, calendar: c)
    XCTAssertEqual(summary[today], CareQueue.DayState(pending: 0, overdue: 0, done: 1))
  }

  func testDailyReminderOverAYearWindowIsCappedButNotEmpty() {
    let now = at(c, 2026, 8, 15, 12)
    let tasks = CareQueue.project(
      [watering(now.addingTimeInterval(-365 * 86400), interval: 1)],
      from: now.addingTimeInterval(-400 * 86400), to: now.addingTimeInterval(400 * 86400),
      calendar: c)
    XCTAssertFalse(tasks.isEmpty)
    XCTAssertLessThanOrEqual(tasks.count, CareQueue.maxOccurrences)
  }

  func testDailyReminderAnchoredFiveHundredDaysBackStillLandsToday() {
    let now = at(c, 2026, 8, 15, 12)
    let dayStart = CareQueue.dayStart(CareQueue.epochDay(of: now, calendar: c), calendar: c)
    let tasks = CareQueue.project(
      [watering(now.addingTimeInterval(-500 * 86400), interval: 1)], from: dayStart,
      to: dayStart.addingTimeInterval(86400), calendar: c)
    XCTAssertEqual(tasks.count, 1)
    XCTAssertEqual(
      CareQueue.epochDay(of: tasks[0].dueAt, calendar: c), CareQueue.epochDay(of: now, calendar: c))
  }

  func testLateCompletionDoesNotRespawnOnTheCompletionDay() {
    let originalDue = at(c, 2026, 8, 10, 9)
    let completed = at(c, 2026, 8, 15, 18)
    let tasks = CareQueue.project(
      [watering(completed)],
      done: [
        .init(
          plantID: plant, reminderID: "1", epochDay: CareQueue.epochDay(of: originalDue, calendar: c))
      ], from: originalDue.addingTimeInterval(-86400), to: completed.addingTimeInterval(86400),
      calendar: c)
    XCTAssertTrue(
      tasks.filter {
        CareQueue.epochDay(of: $0.dueAt, calendar: c) == CareQueue.epochDay(of: completed, calendar: c)
      }.isEmpty)
  }

  func testLatestOccurrenceHasNoLookbackCutoff() {
    let now = at(c, 2026, 8, 15, 12)
    let end = CareQueue.dayStart(CareQueue.epochDay(of: now, calendar: c) + 1, calendar: c)
    let latest = CareQueue.latestOccurrence(
      before: end, watering(now.addingTimeInterval(-1000 * 86400), interval: 1), calendar: c)
    XCTAssertEqual(
      latest.map { CareQueue.epochDay(of: $0.dueAt, calendar: c) },
      CareQueue.epoch(now, c))
  }

  func testFirstOccurrenceIsOneFullIntervalAfterTheAnchor() {
    let task = CareQueue.latestOccurrence(
      before: at(c, 2026, 8, 9), watering(at(c, 2026, 8, 1, 18)), calendar: c)
    XCTAssertEqual(
      task.map { CareQueue.epochDay(of: $0.dueAt, calendar: c) },
      CareQueue.epoch(at(c, 2026, 8, 8, 9), c))
    XCTAssertNil(
      CareQueue.latestOccurrence(
        before: at(c, 2026, 8, 8), watering(at(c, 2026, 8, 1, 18)), calendar: c))
  }

  func testEmptyAndDisabledEmitNothing() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertTrue(CareQueue.project([], from: now, to: now.addingTimeInterval(86400), calendar: c).isEmpty)
    var disabled = watering(now.addingTimeInterval(-100 * 86400))
    disabled.enabled = false
    XCTAssertTrue(
      CareQueue.project(
        [disabled], from: now.addingTimeInterval(-30 * 86400), to: now.addingTimeInterval(30 * 86400),
        calendar: c
      ).isEmpty)
  }

  func testMonthSummaryBucketsTheLastEveningIntoItsOwnMonth() {
    let start = at(c, 2026, 8, 1)
    let end = at(c, 2026, 9, 1)
    let late = CareQueue.Occurrence(
      reminderID: "x", plantID: plant, type: "check", title: "Check",
      dueAt: at(c, 2026, 8, 31, 23, 59), status: .pending)
    let summary = CareQueue.monthSummary([late], from: start, to: end, now: start, calendar: c)
    XCTAssertNotNil(summary[CareQueue.epoch(at(c, 2026, 8, 31), c)])
    XCTAssertNil(summary[CareQueue.epoch(at(c, 2026, 9, 1), c)])
  }

  func testEpochDayMatchesTheLocalDateEastAndWestOfUtc() {
    for zone in ["Europe/Moscow", "America/New_York", "Pacific/Auckland"] {
      let cal = testCalendar(zone)
      XCTAssertEqual(
        CareQueue.epochDay(of: at(cal, 2026, 8, 15), calendar: cal),
        CivilDate(year: 2026, month: 8, day: 15).epochDay, zone)
      let start = CareQueue.dayStart(CivilDate(year: 2026, month: 8, day: 20).epochDay, calendar: cal)
      XCTAssertEqual(CareQueue.epochDay(of: start, calendar: cal), CivilDate(year: 2026, month: 8, day: 20).epochDay)
      XCTAssertEqual(cal.component(.hour, from: start), 0)
      XCTAssertEqual(cal.component(.day, from: start), 20)
    }
  }

  func testForDaySortsByTimeThenTitle() {
    let start = at(c, 2026, 8, 15)
    func item(_ title: String, _ offset: TimeInterval) -> CareQueue.Occurrence {
      CareQueue.Occurrence(
        reminderID: title, plantID: plant, type: "check", title: title,
        dueAt: start.addingTimeInterval(offset), status: .pending)
    }
    let late = item("Zed", 18 * 3600)
    let early = item("Alpha", 8 * 3600)
    let tomorrow = item("Tomorrow", 86400 + 1)
    XCTAssertEqual(
      CareQueue.forDay([late, early, tomorrow], dayStart: start, calendar: c), [early, late])
  }

  func testTwoSameTypeRemindersAreCompletedIndependently() {
    let now = at(c, 2026, 8, 15, 12)
    let anchor = now.addingTimeInterval(-7 * 86400)
    let today = CareQueue.epoch(now, c)
    let tasks = CareQueue.project(
      [watering(anchor, id: "1"), watering(anchor, id: "2")],
      done: [.init(plantID: plant, reminderID: "1", epochDay: today)],
      from: now.addingTimeInterval(-86400), to: now.addingTimeInterval(86400), calendar: c)
    XCTAssertEqual(tasks.first { $0.reminderID == "1" }?.status, .done)
    XCTAssertEqual(tasks.first { $0.reminderID == "2" }?.status, .pending)
  }
}

extension CareQueue {
  static func epoch(_ date: Date, _ calendar: Calendar) -> Int { epochDay(of: date, calendar: calendar) }
}
