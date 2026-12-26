import Foundation

/// The statistics card of the Profile tab (Android `ProfileFragment.loadStats`): plant scans
/// only (a rejected photo, a blurry one or an abstention is not a plant health check), the
/// healthy and diseased counts, the health rate, the most common issue, the scans of the
/// last seven days and the four most frequent issues.
struct ProfileStats: Equatable {
  struct Day: Equatable {
    /// `Calendar` weekday, 1 is Sunday: the index into `weekday_initials` is `weekday - 1`.
    let weekday: Int
    let count: Int
  }
  struct Issue: Equatable {
    let name: String
    let count: Int
  }

  let total: Int
  let healthy: Int
  let diseased: Int
  /// Whole per cent of healthy plant scans, 0 when there are none.
  let healthRate: Int
  let mostCommon: String?
  /// Oldest first, today last.
  let week: [Day]
  let topIssues: [Issue]

  init(scans: [Scan], russian: Bool, now: Date = Date(), calendar: Calendar = .current) {
    let plant = scans.filter { $0.result.reason == nil }
    let healthy = plant.filter { ProfileStats.isHealthy($0.result) }.count
    total = plant.count
    self.healthy = healthy
    diseased = plant.count - healthy
    healthRate = plant.isEmpty ? 0 : healthy * 100 / plant.count

    var counts = [String: Int]()
    var order = [String]()
    for scan in plant where !ProfileStats.isHealthy(scan.result) {
      guard let name = ProfileStats.issueName(scan.result, russian: russian) else { continue }
      if counts[name] == nil { order.append(name) }
      counts[name, default: 0] += 1
    }
    let ranked = order.enumerated()
      .sorted { a, b in
        let left = counts[a.element] ?? 0
        let right = counts[b.element] ?? 0
        return left != right ? left > right : a.offset < b.offset
      }
      .map { Issue(name: $0.element, count: counts[$0.element] ?? 0) }
    topIssues = Array(ranked.prefix(4))
    mostCommon = ranked.first?.name

    let today = calendar.startOfDay(for: now)
    week = (0..<7).map { index in
      let start = calendar.date(byAdding: .day, value: index - 6, to: today) ?? today
      let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
      let count = scans.filter { $0.result.reason == nil && $0.date >= start && $0.date < end }
        .count
      return Day(weekday: calendar.component(.weekday, from: start), count: count)
    }
  }

  static func isHealthy(_ result: Diagnosis) -> Bool {
    if let healthy = result.is_healthy { return healthy }
    return result.class_name?.lowercased() == "healthy"
  }

  static func issueName(_ result: Diagnosis, russian: Bool) -> String? {
    let name = russian ? (result.disease_name_ru ?? result.disease_name) : result.disease_name
    let trimmed = (name ?? result.class_name)?.trimmingCharacters(in: .whitespaces)
    return trimmed?.isEmpty == false ? trimmed : nil
  }
}
