import XCTest

@testable import PlantCore

/// Android LunarCalendarTest, case by case.
final class LunarCalendarTests: XCTestCase {
  func d(_ y: Int, _ m: Int, _ day: Int) -> CivilDate { CivilDate(year: y, month: m, day: day) }

  func testKnownNewMoonEpochIsWithinADayOfAgeZero() {
    let age = LunarCalendar.moonAge(d(2000, 1, 6))
    XCTAssertLessThan(min(age, LunarCalendar.synodicMonth - age), 1.0)
  }

  func testAgeStaysInsideTheSynodicMonth() {
    var date = d(2024, 1, 1)
    for _ in 0..<400 {
      let age = LunarCalendar.moonAge(date)
      XCTAssertTrue(age >= 0 && age < 29.6, "\(date)")
      date = date.plusDays(1)
    }
  }

  func testAugust18Of2026IsAWaxingMoonInScorpio() {
    let info = LunarCalendar.dayInfo(d(2026, 8, 18))
    XCTAssertTrue(info.isWaxing)
    XCTAssertEqual(info.zodiac, .scorpio)
  }

  func testAMonthHasAllItsDaysRated() {
    XCTAssertEqual(LunarCalendar.month(year: 2026, month: 8).count, 31)
    XCTAssertEqual(LunarCalendar.month(year: 2024, month: 2).count, 29)
  }

  func testUpcomingFavourableDaysAreGoodAndAfterToday() {
    let from = d(2026, 8, 18)
    let upcoming = LunarCalendar.upcomingFavourable(from: from, limit: 4)
    XCTAssertEqual(upcoming.count, 4)
    XCTAssertTrue(upcoming.allSatisfy { $0.rating == .good && $0.date > from })
    for category in PlantCategory.allCases {
      let list = LunarCalendar.upcomingFavourable(from: from, limit: 4, category: category)
      XCTAssertEqual(list.count, 4, "\(category)")
      XCTAssertTrue(list.allSatisfy { $0.rating == .good })
    }
  }

  func testRatingDiffersByCategoryOnTheSameDate() {
    // 2026-08-20 is Sagittarius: good for succulents, neutral for foliage plants.
    let date = d(2026, 8, 20)
    XCTAssertEqual(LunarCalendar.zodiac(date), .sagittarius)
    XCTAssertEqual(LunarCalendar.rating(date, category: .succulent), .good)
    XCTAssertEqual(LunarCalendar.rating(date, category: .foliage), .neutral)
  }

  func testAggregateRating() {
    let date = d(2026, 8, 20)
    XCTAssertEqual(
      LunarCalendar.aggregateRating(date, categories: [.succulent, .succulent, .foliage]), .good)
    XCTAssertEqual(LunarCalendar.aggregateRating(date, categories: [.succulent, .foliage]), .neutral)
    XCTAssertEqual(LunarCalendar.aggregateRating(date, categories: []), .neutral)
  }

  func testEveryDayOf2026And2027Computes() {
    var date = d(2026, 1, 1)
    var count = 0
    while date <= d(2027, 12, 31) {
      for category in PlantCategory.allCases { _ = LunarCalendar.dayInfo(date, category: category) }
      count += 1
      date = date.plusDays(1)
    }
    XCTAssertEqual(count, 730)
  }

  func testTwoYearsFromAnyOf2026AreNavigable() {
    for year in 2026...2027 {
      XCTAssertTrue(LunarCalendar.isInRange(d(year, 1, 1)))
      XCTAssertTrue(LunarCalendar.isInRange(d(year, 12, 31)))
      for month in 1...12 {
        XCTAssertEqual(
          LunarCalendar.month(year: year, month: month).count,
          CivilDate.length(year: year, month: month))
      }
    }
  }

  func testClampingStaysInsideTheWindow() {
    XCTAssertEqual(LunarCalendar.clamp(LunarCalendar.minMonth.plusMonths(-1)), LunarCalendar.minMonth)
    XCTAssertEqual(LunarCalendar.clamp(LunarCalendar.maxMonth.plusMonths(1)), LunarCalendar.maxMonth)
    XCTAssertEqual(LunarCalendar.clamp(LunarCalendar.minDate.plusDays(-1)), LunarCalendar.minDate)
    XCTAssertEqual(LunarCalendar.clamp(LunarCalendar.maxDate.plusDays(1)), LunarCalendar.maxDate)
    XCTAssertTrue(LunarCalendar.isInRange(d(2026, 8, 18)))
    XCTAssertFalse(LunarCalendar.isInRange(LunarCalendar.minDate.plusDays(-1)))
    XCTAssertFalse(LunarCalendar.isInRange(LunarCalendar.maxDate.plusDays(1)))
    XCTAssertGreaterThanOrEqual(LunarCalendar.maxMonth.year - LunarCalendar.minMonth.year, 10)
  }

  func testMoonLongitudeMatchesAHighPrecisionEphemeris() {
    // Meeus ch. 47 values from Android's test; 0.5 degrees pins the evection sign.
    let references: [(CivilDate, Double)] = [
      (d(2026, 1, 15), 258.066), (d(2026, 12, 31), 198.251), (d(2027, 6, 10), 157.035),
      (d(2030, 3, 21), 204.975),
    ]
    for (date, expected) in references {
      let actual = LunarCalendar.moonLongitude(date)
      let delta = abs((actual - expected + 180).truncatingRemainder(dividingBy: 360) - 180)
      XCTAssertLessThan(delta, 0.5, "\(date): \(actual) vs \(expected)")
    }
  }

  func testLongitudeIsNormalisedAcrossTheWindow() {
    var date = LunarCalendar.minDate
    while date <= LunarCalendar.maxDate {
      let lon = LunarCalendar.moonLongitude(date)
      XCTAssertTrue(lon >= 0 && lon < 360, "\(date)")
      date = date.plusDays(29)
    }
  }

  func testTheDayBeforeConjunctionIsNewNotWaningCrescent() {
    var date = d(2026, 1, 1)
    var checked = 0
    while date <= d(2027, 12, 31) {
      if LunarCalendar.moonAge(date) >= 28.6 {
        XCTAssertEqual(LunarCalendar.phase(date), .new, "\(date)")
        checked += 1
      }
      date = date.plusDays(1)
    }
    XCTAssertGreaterThan(checked, 0)
  }

  func testWaterSignDaysRecommendWateringForFoliage() {
    var date = LunarCalendar.minDate
    var asserted = false
    while date <= d(2027, 12, 31) {
      let info = LunarCalendar.dayInfo(date, category: .foliage)
      if [.cancer, .scorpio, .pisces].contains(info.zodiac) && !info.favourable.isEmpty {
        XCTAssertTrue(info.favourable.contains(.watering), "\(date)")
        asserted = true
      }
      date = date.plusDays(1)
    }
    XCTAssertTrue(asserted)
  }

  func testCyclePosition() {
    let nearNew = LunarCalendar.cyclePosition(d(2000, 1, 7))
    XCTAssertTrue(nearNew < 0.05 || nearNew > 0.95)
    XCTAssertTrue((0.45...0.55).contains(LunarCalendar.cyclePosition(d(2026, 8, 28))))
  }

  func testTurningPointsAndSucculentWaterSigns() {
    // The rating and the advice agree: a turning-point day is never favourable, it advises
    // against planting and repotting.
    var date = d(2026, 1, 1)
    var turning = 0
    while date <= d(2026, 12, 31) {
      let age = LunarCalendar.moonAge(date)
      if age < 1 || age > LunarCalendar.synodicMonth - 1 {
        XCTAssertEqual(LunarCalendar.rating(date), .bad)
        XCTAssertTrue(LunarCalendar.favourableTasks(date).isEmpty)
        XCTAssertEqual(LunarCalendar.avoidTasks(date), [.planting, .repotting])
        turning += 1
      }
      let info = LunarCalendar.dayInfo(date, category: .succulent)
      if [.cancer, .scorpio, .pisces].contains(info.zodiac), age >= 1,
        age <= LunarCalendar.synodicMonth - 1
      {
        XCTAssertFalse(info.favourable.contains(.watering))
        if !(abs(age - LunarCalendar.synodicMonth / 2) < 1) {
          XCTAssertTrue(info.avoid.contains(.watering), "\(date)")
        }
      }
      XCTAssertLessThanOrEqual(info.favourable.count, 3)
      XCTAssertLessThanOrEqual(info.avoid.count, 2)
      date = date.plusDays(1)
    }
    XCTAssertGreaterThan(turning, 10)
  }

  func testBilingualNames() {
    XCTAssertEqual(LunarCalendar.Zodiac.scorpio.name(ru: true), "Скорпион")
    XCTAssertEqual(LunarCalendar.Zodiac.allCases.count, 12)
    XCTAssertEqual(LunarCalendar.Phase.full.name(ru: false), "Full Moon")
    XCTAssertEqual(LunarCalendar.Task.watering.name(ru: true), "Полив")
    XCTAssertEqual(LunarCalendar.Rating.good.day(ru: false), "favourable day")
  }
}
