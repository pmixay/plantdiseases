import Foundation

/// The scan history screen (Android's GalleryFragment inside MyScansActivity): which scans
/// it lists, its three filters and the date line of a card.
enum MyScansModel {
  /// `GalleryFragment.Filter`, in the order of its chips.
  enum Filter: CaseIterable {
    case all, healthy, diseased
  }

  /// The status colour of a card (`GalleryAdapter`): healthy green, disease red, or the neutral
  /// blue of a live scan that settled nothing.
  enum Status: Equatable {
    case healthy, disease, inconclusive
  }

  /// One card of the history: a photo scan, or a live scan of a whole plant.
  enum Item: Identifiable {
    case photo(Scan)
    case live(LiveScanCard)

    var id: UUID {
      switch self {
      case .photo(let scan): return scan.id
      case .live(let card): return card.passID
      }
    }
    var date: Date {
      switch self {
      case .photo(let scan): return scan.date
      case .live(let card): return card.date
      }
    }
    var status: Status {
      switch self {
      case .photo(let scan): return MyScansModel.status(scan)
      case .live(let card): return MyScansModel.status(card)
      }
    }
  }

  /// The count line of a live scan's card, by Android's string names.
  enum LiveCount: Equatable {
    /// `live_scan_leaf_share`: the leaves behind the verdict, out of the checked ones.
    case share(Int, of: Int)
    /// `live_scan_one_unresolved`
    case oneUnresolved
    /// `live_scan_unresolved_count`
    case unresolved(Int)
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

  static func status(_ card: LiveScanCard) -> Status {
    card.isDiseased ? .disease : card.isHealthy ? .healthy : .inconclusive
  }

  /// Both kinds in one list, newest first.
  static func merged(_ scans: [Scan], _ live: [LiveScanCard]) -> [Item] {
    (listed(scans).map(Item.photo) + live.map(Item.live)).sorted { $0.date > $1.date }
  }

  /// An inconclusive live scan is neither healthy nor diseased, and shows under All.
  static func filtered(_ items: [Item], _ filter: Filter) -> [Item] {
    switch filter {
    case .all: return items
    case .healthy: return items.filter { $0.status == .healthy }
    case .diseased: return items.filter { $0.status == .disease }
    }
  }

  static func count(_ card: LiveScanCard) -> LiveCount {
    switch status(card) {
    case .disease: return .share(card.affected, of: card.checked)
    case .healthy: return .share(card.healthy, of: card.checked)
    case .inconclusive:
      return card.unresolved == 1 ? .oneUnresolved : .unresolved(card.unresolved)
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
