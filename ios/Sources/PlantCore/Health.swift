import Foundation

// Mirror PlantHealth.kt, including rounded scores and the gentler timestamp tie-break.
struct Health {
  struct Reading {
    let date: Date
    let healthy: Bool
    let confidence: Float
    var score: Int {
      let value = confidence.isNaN ? 0 : min(1, max(0, confidence))
      return Int((50 + (healthy ? 50 : -50) * value).rounded())
    }
  }

  enum Status: String {
    case healthy, watch, poor, treatment, recovering, unknown
  }
  let status: Status
  let score: Int?
  let delta: Int?
  /// Scores of the readings in the 60-day window, oldest first: the sparkline.
  let series: [Int]
  /// Whole days between the latest reading and the one `delta` compares it with.
  let deltaDays: Int?

  init(_ history: [Reading], now: Date = Date(), active: Bool = false, due: Int = 0, done: Int = 0)
  {
    let day: TimeInterval = 86400
    let rows = history.filter { now.timeIntervalSince($0.date) <= 60 * day }
      .sorted { ($0.date, $0.score) < ($1.date, $1.score) }
    series = rows.map(\.score)
    guard rows.count >= 2, let last = rows.last else {
      status = active ? .treatment : .unknown
      score = nil
      delta = nil
      deltaDays = nil
      return
    }
    score = last.score
    let base = rows.last { last.date.timeIntervalSince($0.date) >= 7 * day }
    delta = base.map { last.score - $0.score }
    deltaDays = base.map { Int((last.date.timeIntervalSince($0.date) / day).rounded(.down)) }
    let poor = rows.reversed().prefix { $0.score < 25 }
    if active {
      let onTrack = due > 0 && Float(done) / Float(due) >= 0.7
      status = onTrack && (last.score >= 75 || (delta ?? 0) >= 10) ? .recovering : .treatment
    } else if poor.count >= 2, let first = poor.last, last.date.timeIntervalSince(first.date) >= day
    {
      status = .poor
    } else {
      status = last.score >= 75 && (delta ?? 0) > -10 ? .healthy : .watch
    }
  }
}

extension Health {
  /// Direction of `delta`: a change of ten points or more is real (PlantHealth.trendOf).
  enum Trend { case improving, stable, declining }

  static let trendThreshold = 10
  static let minReadings = 2

  var trend: Trend? {
    guard let delta else { return nil }
    if delta <= -Health.trendThreshold { return .declining }
    if delta >= Health.trendThreshold { return .improving }
    return .stable
  }

  /// The status word of Android's PlantHealthUi. An unknown status says whether the plant
  /// was ever scanned.
  func label(russian: Bool, scanCount: Int) -> String {
    switch status {
    case .healthy: return russian ? "Здорово" : "Healthy"
    case .watch: return russian ? "Наблюдение" : "Watch"
    case .poor: return russian ? "Плохое состояние" : "Poor condition"
    case .treatment: return russian ? "Лечение" : "Treatment"
    case .recovering: return russian ? "Восстановление" : "Recovering"
    case .unknown:
      if scanCount == 0 { return russian ? "Сканов пока нет" : "No scans yet" }
      return russian ? "Мало свежих сканов" : "Too few recent scans"
    }
  }

  func trendLabel(russian: Bool) -> String {
    switch trend {
    case .improving?: return russian ? "Улучшается" : "Improving"
    case .stable?: return russian ? "Стабильно" : "Stable"
    case .declining?: return russian ? "Ухудшается" : "Worsening"
    case nil: return russian ? "Истории ещё нет" : "No history yet"
    }
  }

  /// "+12% over 9 days" for the health card, nil without a comparison.
  func deltaText(russian: Bool) -> String? {
    guard let delta, let days = deltaDays else { return nil }
    let amount = (delta >= 0 ? "+" : "") + "\(delta)%"
    return russian
      ? "\(amount) за \(CareText.days(days, russian: true))"
      : "\(amount) over \(CareText.days(days, russian: false))"
  }

  /// The explanation under an empty health card.
  static func needMoreScans(russian: Bool) -> String {
    russian
      ? "Чтобы увидеть динамику здоровья, нужны \(minReadings) свежих скана"
      : "It takes \(minReadings) recent scans to show a health trend"
  }
}
