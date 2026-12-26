import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

struct Capabilities: Decodable {
  struct Family: Decodable {
    let id: String
    let available: Bool
  }
  let families: [Family]
  /// The live scan is open to everyone, guests included, and the server has its iPhone models:
  /// `available` speaks for Android's alone.
  let liveScanOpen: Bool
  var frontier: Bool { families.contains { $0.id == "frontier" && $0.available } }

  private struct LiveScan: Decodable {
    var available: Bool?
    var access: String?
    var coreml: Bool?
  }
  private enum CodingKeys: String, CodingKey { case families, live_scan }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    families = try fields.decode([Family].self, forKey: .families)
    let live = try? fields.decode(LiveScan.self, forKey: .live_scan)
    liveScanOpen = live?.available == true && live?.access == "all" && live?.coreml == true
  }
}

struct Plan: Decodable {
  struct Checkpoint: Decodable {
    let day: Int
    let check: String
  }
  let checkpoints: [Checkpoint]?
  let key_action: String?
  let light_tier: String?
  let humidity_target: String?
  let treatment: [String]?
  let follow_up_days: Int?
  let watering_days: Days?
  enum Days: Decodable {
    case interval(Int)
    case asNeeded
    init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let n = try? value.decode(Int.self), n > 0 {
        self = .interval(n)
      } else if try value.decode(String.self) == "as_needed" {
        self = .asNeeded
      } else {
        throw APIError.invalid
      }
    }
  }
}

struct API {
  static let root = URL(string: "https://pdis.arbuz.lol/api/")!
  /// The account service. It has its own error body: `{"error": {"code": "..."}}`.
  static let account = URL(string: "https://pdis.arbuz.lol/id/v1/")!
  /// Set once by `Session`. Returns the access token of the signed-in member, or nil for a
  /// guest. With `fresh` the token is renewed first, after a request was answered 401.
  static var token: ((_ fresh: Bool) async -> String?)?

  static func request(
    _ path: String, query: [String: String] = [:], body: Data? = nil,
    type: String = "application/json", method: String? = nil, root: URL = API.root
  ) -> URLRequest {
    var parts = URLComponents(
      url: root.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
    if !query.isEmpty {
      parts.queryItems = query.sorted { $0.key < $1.key }.map {
        URLQueryItem(name: $0.key, value: $0.value)
      }
    }
    var request = URLRequest(
      url: parts.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
    request.setValue("PlantDiseases-iOS", forHTTPHeaderField: "User-Agent")
    if let body {
      request.httpMethod = "POST"
      request.httpBody = body
      request.setValue(type, forHTTPHeaderField: "Content-Type")
      request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Idempotency-Key")
    }
    if let method { request.httpMethod = method }
    return request
  }

  static func photo(_ image: Data, locale: String, family: String = "gamma", identify: Bool = false)
    -> URLRequest
  {
    let boundary = UUID().uuidString
    var body = Data(
      "--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"leaf.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
        .utf8)
    body.append(image)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    let query =
      identify
      ? ["locale": locale, "organ": "leaf"]
      : ["locale": locale, "family": family, "training_consent": "false"]
    return request(
      identify ? "identify" : "analyze", query: query, body: body,
      type: "multipart/form-data; boundary=\(boundary)")
  }

  static func json(_ path: String, _ body: [String: Any], method: String? = nil) throws
    -> URLRequest
  {
    request(path, body: try JSONSerialization.data(withJSONObject: body), method: method)
  }

  /// The member's token goes only to the app API, never to another host or path.
  static func scoped(_ request: URLRequest) -> Bool {
    request.url?.absoluteString.hasPrefix(root.absoluteString) == true
  }

  /// Sends a request and returns the body of a 2xx answer. A signed-in member's token is
  /// added to app API requests; after a 401 it is renewed once and the request repeated
  /// with the same idempotency key.
  @discardableResult
  static func send(_ request: URLRequest) async throws -> Data {
    var request = request
    let held = scoped(request) ? await token?(false) : nil
    if let held { request.setValue("Bearer " + held, forHTTPHeaderField: "Authorization") }
    var (data, response) = try await URLSession.shared.data(for: request)
    if (response as? HTTPURLResponse)?.statusCode == 401, held != nil,
      let renewed = await token?(true), renewed != held
    {
      request.setValue("Bearer " + renewed, forHTTPHeaderField: "Authorization")
      (data, response) = try await URLSession.shared.data(for: request)
    }
    guard let http = response as? HTTPURLResponse else { throw APIError.invalid }
    if (200..<300).contains(http.statusCode) { return data }
    // A used-up allowance is kept for the limit dialog (`Store.report`).
    MeteredDenial.record(
      MeteredDenial.read(
        status: http.statusCode, header: { http.value(forHTTPHeaderField: $0) },
        url: request.url, guest: request.value(forHTTPHeaderField: "Authorization") == nil))
    throw APIError(
      status: http.statusCode, body: data,
      throttled: http.value(forHTTPHeaderField: "Retry-After") != nil)
  }

  static func fetch<T: Decodable>(_ request: URLRequest) async throws -> T {
    try JSONDecoder().decode(T.self, from: try await send(request))
  }
}

extension APIError {
  /// Maps a refused request. The code is the server's `detail` string or the account
  /// service's `error.code`, when the body carries one. The server answers 429 both for a
  /// used-up daily allowance and for too many requests in a short time; only the second
  /// carries `Retry-After`, and it is not a quota: it becomes `.server(429, "rate_limited")`.
  init(status: Int, body: Data, throttled: Bool = false) {
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let code =
      json?["detail"] as? String
      ?? (json?["error"] as? [String: Any])?["code"] as? String
    switch status {
    case 401: self = .signInRequired
    case 429: self = throttled ? .server(429, "rate_limited") : .quota
    default: self = .server(status, code)
    }
  }
  /// The refusal code of a `.server` error, for screens that react to one.
  var code: String? {
    if case .server(_, let code) = self { return code }
    return nil
  }
}
