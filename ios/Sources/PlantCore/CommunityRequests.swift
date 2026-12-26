import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A multipart form body, for the photo uploads.
struct Multipart {
  let boundary = "Boundary-" + UUID().uuidString
  private(set) var data = Data()

  var contentType: String { "multipart/form-data; boundary=\(boundary)" }

  mutating func field(_ name: String, _ value: String) {
    data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
    data.append(Data(value.utf8))
    data.append(Data("\r\n".utf8))
  }

  mutating func jpeg(_ name: String, _ bytes: Data) {
    data.append(
      Data(
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
          .utf8))
    data.append(bytes)
    data.append(Data("\r\n".utf8))
  }

  func finished() -> Data {
    var body = data
    body.append(Data("--\(boundary)--\r\n".utf8))
    return body
  }
}

/// A map rectangle, clamped to the globe as the server does (`_valid_bbox`).
struct GeoBox: Equatable {
  var minLat, minLon, maxLat, maxLon: Double

  init(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) {
    self.minLat = max(-90, min(minLat, maxLat))
    self.maxLat = min(90, max(minLat, maxLat))
    self.minLon = max(-180, min(minLon, maxLon))
    self.maxLon = min(180, max(minLon, maxLon))
  }

  init(centerLat: Double, centerLon: Double, latDelta: Double, lonDelta: Double) {
    self.init(
      minLat: centerLat - latDelta / 2, minLon: centerLon - lonDelta / 2,
      maxLat: centerLat + latDelta / 2, maxLon: centerLon + lonDelta / 2)
  }

  var valid: Bool { maxLat > minLat && maxLon > minLon }

  var query: [String: String] {
    [
      "min_lat": Self.format(minLat), "min_lon": Self.format(minLon),
      "max_lat": Self.format(maxLat), "max_lon": Self.format(maxLon),
    ]
  }

  static func format(_ value: Double) -> String { String(format: "%.4f", value) }
}

/// A coarse position, as the community stores it: about 1 km (two decimals), with the
/// reverse-geocoded country code and city. It lives in memory only.
struct CoarseLocation: Equatable {
  let lat: Double
  let lon: Double
  var country: String?
  var city: String?

  init(lat: Double, lon: Double, country: String? = nil, city: String? = nil) {
    self.lat = Self.round(lat)
    self.lon = Self.round(lon)
    self.country = country.flatMap(Self.cleanCountry)
    self.city = city.flatMap(Self.cleanCity)
  }

  static func round(_ value: Double) -> Double { (value * 100).rounded() / 100 }

  /// An ISO alpha-2 code, or nil (the server refuses anything else in the field).
  static func cleanCountry(_ raw: String) -> String? {
    let code = raw.trimmingCharacters(in: .whitespaces).uppercased()
    return code.count == 2 && code.allSatisfy({ $0.isLetter }) ? code : nil
  }

  /// The server keeps letters, digits, spaces and `.'-` in a city name; anything else
  /// makes it refuse the whole upload, so such a name is dropped.
  static func cleanCity(_ raw: String) -> String? {
    let city = String(raw.trimmingCharacters(in: .whitespaces).prefix(80))
    guard !city.isEmpty,
      city.allSatisfy({ $0.isLetter || $0.isNumber || " .'-".contains($0) })
    else { return nil }
    return city
  }

  var query: [String: String] {
    var query = ["lat": String(format: "%.2f", lat), "lon": String(format: "%.2f", lon)]
    if let country { query["country"] = country }
    if let city { query["region"] = city }
    return query
  }
}

/// Request builders for every community route the app calls. Paths, fields and
/// limits follow `server/routes_forum.py`, `routes_community.py` and
/// `routes_moderation.py`.
enum CommunityAPI {
  static let base = "community/"

  // MARK: reading

  static func feed(_ filter: FeedFilter, cursor: String? = nil, limit: Int = 20) -> URLRequest {
    var query = ["tab": filter.tab.rawValue, "limit": String(limit)]
    if filter.tab != .needsHelp { query["sort"] = filter.sort.rawValue }
    if let space = filter.space { query["space"] = space }
    if let cursor { query["cursor"] = cursor }
    return API.request(base + "feed", query: query)
  }

  static func search(_ search: ForumSearch, cursor: String? = nil, limit: Int = 20) -> URLRequest {
    var query = ["limit": String(limit)]
    if let text = search.query { query["q"] = text }
    if search.solvedOnly { query["solved"] = "true" }
    if search.withPhotos { query["with_photos"] = "true" }
    if let condition = search.condition { query["condition"] = condition }
    if let species = search.species { query["species"] = species }
    if let space = search.space { query["space"] = space }
    if let cursor { query["cursor"] = cursor }
    return API.request(base + "search", query: query)
  }

  static func post(_ id: String) -> URLRequest { API.request(base + "posts/" + id) }
  static func spaces() -> URLRequest { API.request(base + "spaces") }
  static func followedSpaces() -> URLRequest { API.request(base + "spaces/following") }

  static func follow(_ slug: String, _ following: Bool) throws -> URLRequest {
    try API.json(base + "spaces/" + slug + "/follow", ["following": following])
  }

  static func activity(since: Int) -> URLRequest {
    API.request(base + "activity", query: ["since": String(max(0, since))])
  }

  static func helper(_ token: String) -> URLRequest { API.request(base + "helpers/" + token) }
  static func myAchievements() -> URLRequest { API.request(base + "me/achievements") }

  static func mediaURL(_ id: String) -> URL { API.root.appendingPathComponent(base + "media/" + id) }

  static func avatarURL(_ author: ForumAuthor?) -> URL? {
    guard let token = author?.author_token, !token.isEmpty, let version = author?.avatar_version
    else { return nil }
    var parts = URLComponents(
      url: API.root.appendingPathComponent(base + "avatars/" + token), resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "v", value: String(version))]
    return parts?.url
  }

  static func thumbURL(_ path: String?) -> URL? {
    guard let path, !path.isEmpty, !path.contains("/"), !path.contains("..") else { return nil }
    return API.root.appendingPathComponent(base + "thumb/" + path)
  }

  // MARK: writing

  static func uploadMedia(_ jpeg: Data, scanToken: String? = nil) -> URLRequest {
    var form = Multipart()
    if let scanToken { form.field("scan_token", scanToken) }
    form.jpeg("image", jpeg)
    return API.request(base + "media", body: form.finished(), type: form.contentType)
  }

  static func createPost(_ draft: ForumDraft, locale: String) throws -> URLRequest {
    try API.json(base + "posts", draft.createBody(locale: locale))
  }

  static func editPost(_ id: String, _ draft: ForumDraft) throws -> URLRequest {
    try API.json(base + "posts/" + id, draft.editBody(), method: "PATCH")
  }

  static func deletePost(_ id: String) -> URLRequest {
    API.request(base + "posts/" + id, method: "DELETE")
  }

  static func like(_ postID: String, _ liked: Bool) throws -> URLRequest {
    try API.json(base + "posts/" + postID + "/like", ["liked": liked])
  }

  static func answer(_ postID: String, _ draft: AnswerDraft) throws -> URLRequest {
    try API.json(base + "posts/" + postID + "/answers", draft.createBody())
  }

  static func editAnswer(_ id: String, _ draft: AnswerDraft) throws -> URLRequest {
    try API.json(base + "answers/" + id, draft.editBody(), method: "PATCH")
  }

  static func deleteAnswer(_ id: String) -> URLRequest {
    API.request(base + "answers/" + id, method: "DELETE")
  }

  /// `reaction` nil clears the member's reaction.
  static func react(_ answerID: String, _ reaction: String?) throws -> URLRequest {
    var body = [String: Any]()
    if let reaction { body["reaction"] = reaction }
    return try API.json(base + "answers/" + answerID + "/reaction", body)
  }

  /// `answerID` nil clears the accepted answer.
  static func accept(_ postID: String, _ answerID: String?) throws -> URLRequest {
    var body = [String: Any]()
    if let answerID { body["answer_id"] = answerID }
    return try API.json(base + "posts/" + postID + "/accept", body)
  }

  // MARK: safety

  static func report(_ target: ForumTarget, _ reason: ReportReason) throws -> URLRequest {
    try API.json(
      base + "forum/report",
      ["target_type": target.type, "target_id": target.id, "reason": reason.rawValue])
  }

  static func block(_ target: ForumTarget) throws -> URLRequest {
    try API.json(base + "forum/block", ["target_type": target.type, "target_id": target.id])
  }

  static func blocks() -> URLRequest { API.request(base + "safety/blocks") }

  static func unblock(_ blockID: String) -> URLRequest {
    API.request(base + "safety/blocks/" + blockID, method: "DELETE")
  }

  static func notices() -> URLRequest { API.request(base + "moderation/notices") }

  static func appeal(_ actionID: String, text: String) throws -> URLRequest {
    try API.json(
      base + "moderation/appeals",
      ["action_id": actionID, "text": String(text.prefix(ForumLimits.appeal))])
  }

  // MARK: shared scans and the map

  static func map(_ box: GeoBox, disease: String? = nil, days: Int = 30) -> URLRequest {
    var query = box.query
    query["days"] = String(days)
    if let disease { query["disease"] = disease }
    return API.request(base + "map", query: query)
  }

  static func heatmap(_ box: GeoBox, disease: String? = nil, days: Int = 30) -> URLRequest {
    var query = box.query
    query["days"] = String(days)
    if let disease { query["disease"] = disease }
    return API.request(base + "heatmap", query: query)
  }

  /// The nearby feed. Without a location only the worldwide scope has an anchor.
  static func nearby(
    scope: NearbyScope, location: CoarseLocation?, cursor: String? = nil, limit: Int = 20
  ) -> URLRequest {
    var query = ["scope": scope.rawValue, "limit": String(limit), "ranking": "recent"]
    if scope != .worldwide, let location {
      query.merge(location.query) { $1 }
    }
    if let cursor { query["cursor"] = cursor }
    return API.request(base + "nearby", query: query)
  }

  static func bySpecies(_ species: String, location: CoarseLocation?, limit: Int = 12)
    -> URLRequest
  {
    var query = ["species": species, "limit": String(limit)]
    if let location { query.merge(location.query) { $1 } }
    return API.request(base + "by-species", query: query)
  }

  /// Opening someone's shared scan; the server dedupes per viewer.
  static func view(_ scanIDs: [String]) throws -> URLRequest {
    var seen = Set<String>()
    let ids = Array(scanIDs.filter { seen.insert($0).inserted }.prefix(50))
    if ids.count == 1 { return try API.json(base + "view", ["scan_id": ids[0]]) }
    return try API.json(base + "view", ["scan_ids": ids])
  }

  /// Publishes a scan to the community map (`POST /community/scan`). The photo must be the
  /// exact bytes the server analysed for `share.token`.
  static func shareScan(
    _ share: ScanShare, jpeg: Data, location: CoarseLocation?, locale: String,
    species: String? = nil, speciesScore: Double? = nil
  ) -> URLRequest {
    var form = Multipart()
    form.field("scan_id", share.token)
    form.field("disease", share.disease)
    if let confidence = share.confidence {
      form.field("confidence", String(format: "%.4f", min(1, max(0, confidence))))
    }
    if let species, !species.isEmpty { form.field("species", String(species.prefix(120))) }
    if let speciesScore, speciesScore > 0 {
      form.field("species_score", String(format: "%.4f", min(1, speciesScore)))
    }
    if let location {
      if let country = location.country { form.field("country", country) }
      form.field("region", location.city ?? "")
      form.field("lat", String(format: "%.2f", location.lat))
      form.field("lon", String(format: "%.2f", location.lon))
    }
    form.field("locale", locale)
    form.jpeg("image", jpeg)
    return API.request(base + "scan", body: form.finished(), type: form.contentType)
  }
}

/// What a report or a block points at.
struct ForumTarget: Equatable, Identifiable {
  let type: String
  let id: String
  /// The author's public token, so their content can leave the lists at once.
  var author: String?

  static func post(_ post: ForumPost) -> ForumTarget {
    ForumTarget(type: "post", id: post.id, author: post.author?.author_token)
  }
  static func answer(_ answer: ForumAnswer) -> ForumTarget {
    ForumTarget(type: "answer", id: answer.id, author: answer.author?.author_token)
  }
}

enum NearbyScope: String, CaseIterable, Identifiable {
  case nearby, country, worldwide
  var id: String { rawValue }
  var needsLocation: Bool { self != .worldwide }
}
