import Foundation

/// Where a leaf sits among the collected ones: 0 upper, 1 middle, 2 lower.
enum LeafBand {
  /// In one picture. Leaves side by side differ by less than one of them is high.
  static func thirds(_ places: [LiveBox?]) -> [Int?] {
    let heights = places.compactMap { $0?.height }
    return thirds(places.map { $0?.y }, least: heights.reduce(0, +) / Float(max(1, heights.count)))
  }

  /// In space, by metres upwards.
  static func thirds(heights: [Float?]) -> [Int?] {
    thirds(heights.map { $0.map(-) }, least: 0.05)
  }

  /// Thirds from the highest to the lowest leaf. `depths` grow downwards. Nil for a leaf without
  /// a place, and for all when most have none or they lie within `least` of each other.
  private static func thirds(_ depths: [Float?], least: Float) -> [Int?] {
    let known = depths.compactMap { $0 }
    guard known.count * 2 > depths.count, let top = known.min(), let bottom = known.max(),
      bottom > top, bottom - top >= least else { return depths.map { _ in nil } }
    return depths.map { depth in depth.map { min(2, Int(3 * ($0 - top) / (bottom - top))) } }
  }

  /// The part of the plant with at least three quarters of the affected leaves. A checked leaf
  /// must sit elsewhere: a scan of the lower leaves alone cannot say that the damage is mostly
  /// there. Counts certain answers only.
  static func affected(_ rows: [LeafAnswer]) -> Int? {
    let checked = rows.filter(\.certain)
    let sick = checked.filter { !$0.healthy }
    guard sick.count >= 3 else { return nil }
    return (0...2).first { band in
      sick.filter { $0.photo.band == band }.count * 4 >= sick.count * 3
        && checked.contains { $0.photo.band != nil && $0.photo.band != band }
    }
  }
}

/// Leaves with a certain problem out of the `clear` ones, those with any certain answer.
struct LeafShare: Equatable {
  let affected, clear, unclear: Int

  /// Nil when most leaves are unclear: a difference could be in the photos alone.
  init?(_ rows: [LeafAnswer]) {
    let certain = rows.filter(\.certain)
    unclear = rows.count - certain.count
    guard !certain.isEmpty, certain.count >= unclear else { return nil }
    affected = certain.filter { !$0.healthy }.count
    clear = certain.count
  }
}

/// Two live scans of one plant. They may have looked at different leaves, so this supports a
/// statement about the counts and none about a single leaf.
struct LeafComparison: Equatable {
  let now, before: LeafShare
  let date: Date

  init?(_ record: LeafRecord, before old: LeafRecord) {
    guard let now = LeafShare(record.rows), let before = LeafShare(old.rows) else { return nil }
    self.now = now
    self.before = before
    date = old.date
  }
}
