import Foundation

// Decisions the community screens make, kept out of the views: the forum avatars'
// monogram and colour, the "search with your last scan" query and the one-time
// moderator decision popup. Each follows the Android code named on it.

/// A member's monogram avatar (Android `util/Avatars`): initials from the nickname and a
/// colour from a fixed palette, both derived from the nickname alone.
enum ForumMonogram {
  /// Android's palette, in its order (`Avatars.PALETTE`), as 0xRRGGBB.
  static let palette: [UInt32] = [
    0x16A34A, 0x2563EB, 0xD97706, 0xDC2626, 0x7C3AED, 0x0891B2, 0xDB2777, 0x65A30D,
  ]

  /// Java's 31-based string hash on UTF-16 units, kept positive (`Avatars.stableHash`).
  static func stableHash(_ seed: String?) -> Int {
    guard let seed, !seed.isEmpty else { return 0 }
    var hash: Int32 = 0
    for unit in seed.utf16 {
      hash = (hash &* 31 &+ Int32(unit)) & 0x7FFF_FFFF
    }
    return Int(hash)
  }

  /// The palette entry for a nickname (`Avatars.colorFor`).
  static func colorIndex(_ seed: String?) -> Int { stableHash(seed) % palette.count }

  /// "Томатный Король 42" gives "ТК", "Botanist" gives "BO"; a nickname without a real
  /// word gives two letters from its hash (`Avatars.monogramForNick`).
  static func text(_ nickname: String?) -> String {
    let nick = (nickname ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if nick.isEmpty { return hashed(nickname) }
    let words = nick.split(whereSeparator: { $0.isWhitespace }).map(String.init)
      .filter { $0.count >= 3 && ($0.first?.isLetter ?? false) }
    if words.count >= 2, let a = words[0].first, let b = words[1].first {
      return (String(a) + String(b)).uppercased()
    }
    if let word = words.first { return String(word.prefix(2)).uppercased() }
    return hashed(nickname)
  }

  private static func hashed(_ token: String?) -> String {
    let hash = stableHash(token)
    let base = Int(UnicodeScalar("A").value)
    let first = UnicodeScalar(base + hash % 26).map(String.init) ?? "A"
    let second = UnicodeScalar(base + (hash / 26) % 26).map(String.init) ?? "A"
    return first + second
  }
}

/// "Search with your last scan" (Android `ForumSearchActivity.loadLastScan`): the newest
/// saved scan's condition, and its species when one was recognised.
struct ForumScanQuery: Equatable {
  let condition: String
  let species: String?

  /// Nil when there is no scan, the newest has no condition, or it was not a plant.
  static func latest(in scans: [Scan]) -> ForumScanQuery? {
    guard let newest = scans.max(by: { $0.date < $1.date }) else { return nil }
    let key = (newest.result.class_name ?? "").trimmingCharacters(in: .whitespaces)
    guard !key.isEmpty, key != "not_a_plant" else { return nil }
    let latin = newest.result.species?.best?.scientific_name?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return ForumScanQuery(condition: key, species: latin?.isEmpty == false ? latin : nil)
  }
}

/// The moderator decision that pops up once over Community (Android
/// `CommunityFragment.showNewDecision`).
enum ForumDecisionPopup {
  /// Older decisions are not worth interrupting for: seven days.
  static let maxAge = 7 * 24 * 60 * 60

  /// The decision to show now, if any, and the time to remember as shown. The newest
  /// decision is remembered even when it is too old to show, so it never pops up later.
  static func pick(_ notices: [ModNotice], shownAt: Int, now: Int) -> (
    show: ModNotice?, shownAt: Int
  ) {
    guard let newest = notices.max(by: { ($0.created_at ?? 0) < ($1.created_at ?? 0) }),
      let created = newest.created_at, created > shownAt
    else { return (nil, shownAt) }
    return (now - created > maxAge ? nil : newest, created)
  }
}
