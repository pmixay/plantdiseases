import Foundation

// Port of Android util/LunarCalendar.kt, rule for rule. Offline lunar-gardening calculator:
// arithmetic on the date plus the plant's category. The Moon's ecliptic longitude uses the
// standard four-term series, good to about 0.3 degrees, far inside the tolerance of a gardening
// calendar. Dates are `CivilDate`s, so nothing here depends on a time zone.

enum LunarCalendar {
  /// Mean synodic month, days.
  static let synodicMonth = 29.530588853
  /// Julian Day of the mean new-moon reference 2000-01-06 14:24 UT.
  static let newMoonEpochJD = 2_451_550.1
  /// Julian Day of J2000.0.
  static let j2000JD = 2_451_545.0

  /// The calendar only navigates within this fixed window (Android MIN_MONTH / MAX_MONTH).
  static let minMonth = YearMonth(year: 2020, month: 1)
  static let maxMonth = YearMonth(year: 2040, month: 12)
  static var minDate: CivilDate { minMonth.firstDay }
  static var maxDate: CivilDate { maxMonth.lastDay }

  enum Phase: CaseIterable {
    case new, waxingCrescent, firstQuarter, waxingGibbous, full, waningGibbous, lastQuarter,
      waningCrescent

    func name(ru: Bool) -> String {
      switch self {
      case .new: return ru ? "Новолуние" : "New Moon"
      case .waxingCrescent, .waxingGibbous: return ru ? "Растущая Луна" : "Waxing Moon"
      case .firstQuarter: return ru ? "Первая четверть" : "First Quarter"
      case .full: return ru ? "Полнолуние" : "Full Moon"
      case .waningGibbous, .waningCrescent: return ru ? "Убывающая Луна" : "Waning Moon"
      case .lastQuarter: return ru ? "Последняя четверть" : "Last Quarter"
      }
    }
  }

  enum Zodiac: Int, CaseIterable {
    case aries, taurus, gemini, cancer, leo, virgo, libra, scorpio, sagittarius, capricorn,
      aquarius, pisces

    func name(ru: Bool) -> String {
      let en = [
        "Aries", "Taurus", "Gemini", "Cancer", "Leo", "Virgo", "Libra", "Scorpio", "Sagittarius",
        "Capricorn", "Aquarius", "Pisces",
      ]
      let ruNames = [
        "Овен", "Телец", "Близнецы", "Рак", "Лев", "Дева", "Весы", "Скорпион", "Стрелец",
        "Козерог", "Водолей", "Рыбы",
      ]
      return (ru ? ruNames : en)[rawValue]
    }
  }

  enum Rating {
    case good, neutral, bad

    /// The legend word, plural ("favourable days").
    func legend(ru: Bool) -> String {
      switch self {
      case .good: return ru ? "благоприятные" : "favourable"
      case .neutral: return ru ? "нейтральные" : "neutral"
      case .bad: return ru ? "неблагоприятные" : "unfavourable"
      }
    }

    /// The singular phrase of one day ("favourable day").
    func day(ru: Bool) -> String {
      switch self {
      case .good: return ru ? "благоприятный день" : "favourable day"
      case .neutral: return ru ? "нейтральный день" : "neutral day"
      case .bad: return ru ? "неблагоприятный день" : "unfavourable day"
      }
    }
  }

  enum Task: CaseIterable {
    case planting, repotting, feeding, watering, pruning

    func name(ru: Bool) -> String {
      switch self {
      case .planting: return ru ? "Посадка" : "Planting"
      case .repotting: return ru ? "Пересадка" : "Repotting"
      case .feeding: return ru ? "Подкормка" : "Feeding"
      case .watering: return ru ? "Полив" : "Watering"
      case .pruning: return ru ? "Обрезка" : "Pruning"
      }
    }

    var symbol: String {
      switch self {
      case .planting: return "tree"
      case .repotting: return "shippingbox"
      case .feeding: return "leaf"
      case .watering: return "drop"
      case .pruning: return "scissors"
      }
    }
  }

  /// Everything the screen needs for one calendar day.
  struct DayInfo {
    let date: CivilDate
    let phase: Phase
    let zodiac: Zodiac
    /// 0 is new, 1 is full.
    let illumination: Double
    let isWaxing: Bool
    let rating: Rating
    let favourable: [Task]
    let avoid: [Task]
  }

  // MARK: Astronomy

  /// Julian Day at 12:00 UT on the date.
  private static func julianDay(_ date: CivilDate) -> Double { Double(date.epochDay) + 2_440_588.0 }

  /// Days since the last new moon, 0 up to one synodic month.
  static func moonAge(_ date: CivilDate) -> Double {
    let age = (julianDay(date) - newMoonEpochJD).truncatingRemainder(dividingBy: synodicMonth)
    return age < 0 ? age + synodicMonth : age
  }

  static func illumination(_ date: CivilDate) -> Double {
    (1 - cos(2 * Double.pi * moonAge(date) / synodicMonth)) / 2
  }

  static func isWaxing(_ date: CivilDate) -> Bool { moonAge(date) < synodicMonth / 2 }

  /// Position in the synodic month: 0 new, 0.5 full, towards 1 new again.
  static func cyclePosition(_ date: CivilDate) -> Double { moonAge(date) / synodicMonth }

  static func phase(_ date: CivilDate) -> Phase {
    let age = moonAge(date)
    // Symmetric about conjunction: the day before the new moon is as much "new" as the day
    // after it, matching `isTurningPoint`.
    if age >= synodicMonth - 1.0 { return .new }
    switch age {
    case 0.0...1.0: return .new
    case 1.0...6.4: return .waxingCrescent
    case 6.4...8.4: return .firstQuarter
    case 8.4...13.8: return .waxingGibbous
    case 13.8...15.8: return .full
    case 15.8...21.1: return .waningGibbous
    case 21.1...23.1: return .lastQuarter
    default: return .waningCrescent
    }
  }

  /// Ecliptic longitude of the Moon in degrees, 0..360.
  static func moonLongitude(_ date: CivilDate) -> Double {
    let d = julianDay(date) - j2000JD
    let meanLongitude = 218.316 + 13.176396 * d
    let meanAnomaly = 134.963 + 13.064993 * d
    let elongation = 297.850 + 12.190749 * d
    let sunAnomaly = 357.529 + 0.98560028 * d
    func rad(_ degrees: Double) -> Double { degrees * Double.pi / 180 }
    // The evection argument is (M - 2D), not (2D - M): sin is odd, so the other way round
    // flips the term's sign and swings the result by up to 2.5 degrees.
    let lambda =
      meanLongitude + 6.289 * sin(rad(meanAnomaly)) - 1.274 * sin(rad(meanAnomaly - 2 * elongation))
      + 0.658 * sin(rad(2 * elongation)) - 0.186 * sin(rad(sunAnomaly))
    let normalised = lambda.truncatingRemainder(dividingBy: 360)
    return normalised < 0 ? normalised + 360 : normalised
  }

  static func zodiac(_ date: CivilDate) -> Zodiac {
    let index = Int((moonLongitude(date) / 30).rounded(.down))
    return Zodiac(rawValue: min(11, max(0, index))) ?? .aries
  }

  // MARK: Navigation bounds

  static func clamp(_ month: YearMonth) -> YearMonth { min(max(month, minMonth), maxMonth) }

  static func clamp(_ date: CivilDate) -> CivilDate {
    if date < minDate { return minDate }
    if date > maxDate { return maxDate }
    return date
  }

  static func isInRange(_ date: CivilDate) -> Bool { date >= minDate && date <= maxDate }

  // MARK: Gardening rules

  private struct Rules {
    let goodSigns: Set<Zodiac>
    let badSigns: Set<Zodiac>
    let waxingTasks: [Task]
    let waningTasks: [Task]
    let avoidWaterOnWaterSigns: Bool
  }

  private static let waterSigns: Set<Zodiac> = [.cancer, .scorpio, .pisces]

  private static let rules: [PlantCategory: Rules] = [
    .fruiting: Rules(
      goodSigns: [.cancer, .scorpio, .pisces, .libra, .taurus],
      badSigns: [.leo, .aquarius, .aries],
      waxingTasks: [.planting, .feeding, .repotting], waningTasks: [.pruning, .repotting],
      avoidWaterOnWaterSigns: false),
    .root: Rules(
      goodSigns: [.taurus, .capricorn, .virgo, .scorpio],
      badSigns: [.leo, .aquarius, .gemini],
      waxingTasks: [.feeding], waningTasks: [.planting, .repotting, .pruning],
      avoidWaterOnWaterSigns: false),
    .leafy: Rules(
      goodSigns: [.cancer, .scorpio, .pisces, .libra],
      badSigns: [.leo, .aries, .aquarius],
      waxingTasks: [.planting, .feeding, .watering], waningTasks: [.pruning],
      avoidWaterOnWaterSigns: false),
    .flowering: Rules(
      goodSigns: [.libra, .cancer, .pisces, .taurus, .virgo],
      badSigns: [.leo, .aries, .aquarius],
      waxingTasks: [.planting, .feeding, .repotting], waningTasks: [.pruning, .repotting],
      avoidWaterOnWaterSigns: false),
    .succulent: Rules(
      goodSigns: [.capricorn, .taurus, .virgo, .sagittarius, .leo],
      badSigns: [.cancer, .scorpio, .pisces],
      waxingTasks: [.repotting, .planting], waningTasks: [.pruning, .repotting],
      avoidWaterOnWaterSigns: true),
    .foliage: Rules(
      goodSigns: [.cancer, .scorpio, .pisces, .virgo, .libra],
      badSigns: [.leo, .aries, .aquarius],
      waxingTasks: [.repotting, .feeding, .planting], waningTasks: [.pruning, .repotting],
      avoidWaterOnWaterSigns: false),
    .herb: Rules(
      goodSigns: [.cancer, .pisces, .scorpio, .gemini, .libra],
      badSigns: [.aries, .leo, .capricorn],
      waxingTasks: [.planting, .feeding, .watering], waningTasks: [.pruning],
      avoidWaterOnWaterSigns: false),
  ]

  private static func rules(for category: PlantCategory) -> Rules { rules[category]! }

  /// New and full moon days: the classic "do nothing" window.
  private static func isTurningPoint(_ date: CivilDate) -> Bool {
    let age = moonAge(date)
    return age < 1.0 || age > synodicMonth - 1.0
      || (age > synodicMonth / 2 - 1.0 && age < synodicMonth / 2 + 1.0)
  }

  static func rating(_ date: CivilDate, category: PlantCategory = .foliage) -> Rating {
    if isTurningPoint(date) { return .bad }
    let sign = zodiac(date)
    let rule = rules(for: category)
    if rule.badSigns.contains(sign) { return .bad }
    if rule.goodSigns.contains(sign) { return .good }
    return .neutral
  }

  /// A garden-wide day colour: the rating shared by most plants, counted per plant. Ties,
  /// including any tie with NEUTRAL, and an empty garden resolve to NEUTRAL.
  static func aggregateRating(_ date: CivilDate, categories: [PlantCategory]) -> Rating {
    if categories.isEmpty { return .neutral }
    var counts = [Rating: Int]()
    for category in categories { counts[rating(date, category: category), default: 0] += 1 }
    let most = counts.values.max() ?? 0
    let leaders = counts.filter { $0.value == most }.map(\.key)
    return leaders.count == 1 ? leaders[0] : .neutral
  }

  /// Tasks the day suits, most recommended first, capped at three. A waxing moon favours
  /// above-ground work, a waning one pruning and root work, a water sign watering (except
  /// for succulents, which hold off).
  static func favourableTasks(_ date: CivilDate, category: PlantCategory = .foliage) -> [Task] {
    if isTurningPoint(date) { return [] }
    let rule = rules(for: category)
    let sign = zodiac(date)
    let waxing = isWaxing(date)
    if rule.badSigns.contains(sign) { return waxing ? [] : [.pruning] }
    let base = waxing ? rule.waxingTasks : rule.waningTasks
    let water: [Task] = waterSigns.contains(sign) && !rule.avoidWaterOnWaterSigns ? [.watering] : []
    // Water first: the cap is three and several categories already list three waxing tasks.
    var seen = [Task]()
    for task in water + base where !seen.contains(task) { seen.append(task) }
    return Array(seen.prefix(3))
  }

  /// Tasks to postpone, the complement of `favourableTasks`, capped at two.
  static func avoidTasks(_ date: CivilDate, category: PlantCategory = .foliage) -> [Task] {
    if isTurningPoint(date) { return [.planting, .repotting] }
    let rule = rules(for: category)
    let forced: [Task] =
      rule.avoidWaterOnWaterSigns && waterSigns.contains(zodiac(date)) ? [.watering] : []
    let good = favourableTasks(date, category: category)
    let rest = Task.allCases.filter { !good.contains($0) && !forced.contains($0) }
    return Array((forced + rest).prefix(2))
  }

  static func dayInfo(_ date: CivilDate, category: PlantCategory = .foliage) -> DayInfo {
    DayInfo(
      date: date, phase: phase(date), zodiac: zodiac(date), illumination: illumination(date),
      isWaxing: isWaxing(date), rating: rating(date, category: category),
      favourable: favourableTasks(date, category: category),
      avoid: avoidTasks(date, category: category))
  }

  /// Every day of the month, in order: the grid source.
  static func month(year: Int, month: Int, category: PlantCategory = .foliage) -> [DayInfo] {
    let first = CivilDate(year: year, month: month, day: 1)
    return (0..<first.lengthOfMonth).map { dayInfo(first.plusDays($0), category: category) }
  }

  /// The next `limit` favourable days strictly after `from`, looking at most 90 days ahead
  /// and never past the window.
  static func upcomingFavourable(
    from: CivilDate, limit: Int = 4, category: PlantCategory = .foliage
  ) -> [DayInfo] {
    var result = [DayInfo]()
    var date = clamp(from).plusDays(1)
    var looked = 0
    while date <= maxDate && looked < 90 && result.count < limit {
      let info = dayInfo(date, category: category)
      if info.rating == .good { result.append(info) }
      date = date.plusDays(1)
      looked += 1
    }
    return result
  }
}
