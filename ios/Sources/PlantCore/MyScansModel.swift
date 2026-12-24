import Foundation

/// The scan history screen (Android's GalleryFragment inside MyScansActivity): which scans
/// it lists, its three filters and the date line of a card.
enum MyScansModel {
  /// `GalleryFragment.Filter`, in the order of its chips.
  enum Filter: CaseIterable {
    case all, healthy, diseased
  }

  /// The status colour of a card (`GalleryAdapter`): healthy green, disease red.
  enum Status: Equatable {
    case healthy, disease
  }

  /// Rejections never belong in the gallery: a scan is listed only when it gave a verdict
  /// (not "not a plant", blurry, out of distribution or inconclusive). Newest first.
  static func listed(_ scans: [Scan]) -> [Scan] {
    scans.filter { $0.result.reason == nil }.sorted { $0.date > $1.date }
  }

  static func isHealthy(_ scan: Scan) -> Bool {
    scan.result.is_healthy ?? (scan.result.class_name == "healthy")
  }

  static func status(_ scan: Scan) -> Status { isHealthy(scan) ? .healthy : .disease }

  static func filtered(_ scans: [Scan], _ filter: Filter) -> [Scan] {
    switch filter {
    case .all: return scans
    case .healthy: return scans.filter { isHealthy($0) }
    case .diseased: return scans.filter { !isHealthy($0) }
    }
  }

  /// The confidence as Android's whole percent (`(confidence * 100).toInt()`).
  static func percent(_ scan: Scan) -> Int? {
    guard let confidence = scan.result.confidence else { return nil }
    return Int(confidence * 100)
  }

  /// `ImageUtils.formatRelativeDate`: whole 24-hour periods since the scan.
  enum Age: Equatable {
    case today
    case yesterday
    case daysAgo(Int)
    /// Older than a month (or in the future): the date and time, `dd.MM.yyyy HH:mm`.
    case stamp(String)
  }

  static func age(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> Age {
    let days = Int(now.timeIntervalSince(date) / 86_400)
    switch days {
    case 0: return .today
    case 1: return .yesterday
    case 2...30: return .daysAgo(days)
    default:
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = timeZone
      formatter.dateFormat = "dd.MM.yyyy HH:mm"
      return .stamp(formatter.string(from: date))
    }
  }
}
