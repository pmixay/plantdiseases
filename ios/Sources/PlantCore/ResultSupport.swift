import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The verdict the result screen names and the class it is keyed to.
enum ResultVerdict {
  /// The class key of an accepted verdict, nil for a rejection.
  static func classKey(_ d: Diagnosis) -> String? {
    guard d.reason == nil else { return nil }
    let key = d.class_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !key.isEmpty { return key }
    let name = d.disease_name?.lowercased().replacingOccurrences(of: " ", with: "_") ?? ""
    return name.isEmpty ? nil : name
  }

  /// The name a new plant from this scan is suggested: the detected species' common name,
  /// else the localized verdict.
  static func suggestedPlantName(_ d: Diagnosis, russian: Bool) -> String {
    let common = d.species?.best?.common_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !common.isEmpty { return common }
    return d.title(russian)
  }

  /// The confidence of the detected species, as a whole percent.
  static func speciesPercent(_ d: Diagnosis) -> Int? {
    guard let score = d.species?.best?.score, score.isFinite else { return nil }
    return Int(max(0, min(1, score)) * 100)
  }
}

/// The saved conversation with the plant doctor about one scan (Android keeps it per scan in
/// Room), and the session counter a clear moves on so the server starts a fresh history.
struct DoctorTranscript: Codable, Equatable {
  struct Entry: Codable, Equatable {
    /// "user" or "bot", as Android stores them.
    var role: String
    var text: String
    var at: Date
  }
  var entries: [Entry] = []
  var epoch = 0

  static let limit = 200

  mutating func add(_ role: String, _ text: String, at date: Date = Date()) {
    entries.append(Entry(role: role, text: text, at: date))
    if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
  }

  /// Clearing empties the conversation and moves to a new server session.
  mutating func clear() {
    entries = []
    epoch += 1
  }

  /// Why a question got no answer, as Android words it (`chat_err_*`).
  enum Failure: Equatable {
    case turnCap, tokenCap, noKey, rejected, noReply, unavailable
    case noNetwork, timeout, rateLimit, generic
  }

  /// A refusal the server sent with HTTP 200.
  static func failure(reason: String?) -> Failure {
    switch reason {
    case "session_turn_cap": return .turnCap
    case "session_token_cap": return .tokenCap
    case "no_api_key": return .noKey
    case "message_too_long", "empty_message": return .rejected
    case "empty_reply", "api_error": return .noReply
    default: return .unavailable
    }
  }

  /// A request that failed on the way.
  static func failure(error: Error) -> Failure {
    if let url = error as? URLError {
      switch url.code {
      case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return .noNetwork
      case .timedOut: return .timeout
      default: return .generic
      }
    }
    if case APIError.server(let status, _) = error, status == 429 { return .rateLimit }
    return .generic
  }
}
