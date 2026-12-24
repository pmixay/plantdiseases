import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Community membership, as Android's `CommunityJoin` and `CommunityUploader` define it: a
// member has sharing on and location granted; while signed in, each accepted server scan
// they make is published to the community (photo, diagnosis, approximate area), once.

/// Which scan tokens were already offered to the community, so a scan is published at
/// most once even when its result opens again.
struct ShareAttempts: Codable, Equatable {
  private(set) var tokens = [String]()
  static let limit = 200

  func tried(_ token: String) -> Bool { tokens.contains(token) }

  mutating func record(_ token: String) {
    guard !tried(token) else { return }
    tokens.append(token)
    if tokens.count > Self.limit { tokens.removeFirst(tokens.count - Self.limit) }
  }

  /// Android publishes right after the analysis; a result opened later is not published.
  /// A scan counts as just made for this long after it was saved.
  static let freshness: TimeInterval = 15 * 60

  static func fresh(_ saved: Date, now: Date = Date()) -> Bool {
    let age = now.timeIntervalSince(saved)
    return age >= -60 && age < freshness
  }
}

/// The "scans like this one" strip under a result (`util/SimilarScans.kt`).
enum ShareSimilar {
  /// The same disease, and the same species when both sides name one.
  static func filter(_ items: [CommunityScanItem], disease: String, species: String?)
    -> [CommunityScanItem]
  {
    let want = species?.trimmingCharacters(in: .whitespaces).lowercased()
    return items.filter { item in
      guard item.disease == disease else { return false }
      let theirs = item.species?.trimmingCharacters(in: .whitespaces).lowercased()
      guard let want, !want.isEmpty, let theirs, !theirs.isEmpty else { return true }
      return theirs == want
    }
  }

  /// A locked strip only has to look alive: the similar scans when there are any,
  /// otherwise the region's recent diagnoses.
  static func lockedItems(similar: [CommunityScanItem], recent: [CommunityScanItem])
    -> [CommunityScanItem]
  {
    similar.isEmpty ? recent : similar
  }

  /// `GET /community/nearby` narrowed to a disease and a species, the scope left to the
  /// server. Members send their coarse location; without it the server widens the scope.
  static func request(
    disease: String?, species: String?, location: CoarseLocation?, limit: Int = 12
  ) -> URLRequest {
    var query = ["limit": String(limit)]
    if let location { query.merge(location.query) { $1 } }
    if let disease, !disease.isEmpty { query["disease"] = disease }
    if let species, !species.isEmpty { query["species"] = species }
    return API.request(CommunityAPI.base + "nearby", query: query)
  }

  /// "≈ N km": the server rounds positions to about 1 km, so the distance floors at 1.
  static func kilometres(_ distance: Double?) -> Int? {
    guard let distance else { return nil }
    return max(1, Int(distance.rounded()))
  }
}

/// Only an explicit Join on this screen may start sharing. A permission callback or a
/// return from Settings by itself is never consent. Both accuracy levels count.
enum CommunityLocationAccess: Equatable {
  case undecided, allowed, denied, restricted

  func isMember(sharing: Bool) -> Bool { sharing && self == .allowed }
}

enum CommunityJoinState: Equatable {
  case offer, waiting, settings, restricted, joined

  mutating func join(_ access: CommunityLocationAccess) {
    guard self == .offer else { return }
    self = .waiting
    refresh(access)
  }

  mutating func refresh(_ access: CommunityLocationAccess) {
    guard self != .offer, self != .joined else { return }
    switch access {
    case .allowed: self = .joined
    case .denied: self = .settings
    case .restricted: self = .restricted
    // Turning system services back on can leave app permission undecided.
    case .undecided: if self != .waiting { self = .offer }
    }
  }

  mutating func cancel() { self = .offer }
}
