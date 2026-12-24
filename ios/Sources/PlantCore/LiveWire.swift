import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// The two uploads of a live pass, from memory (Android's `LiveScanRepository`). Both carry the
// pass id as their idempotency key, so the server charges one live scan for the plant however
// many requests and retries the pass takes.

/// The complete answer about the submitted photos, in the order sent. A disabled server
/// answers `available: false` only.
struct LiveConfirmation: Decodable {
  var available: Bool?
  var results: [Diagnosis]?
  /// The second opinion on the photos Gamma was least sure of.
  var frontier: LiveFrontier?
}

/// `status` is `ran`, `partial`, `failed`, `timeout`, `not_needed` or `unavailable`.
struct LiveFrontier: Decodable, Equatable {
  /// A photo whose result now holds the Frontier answer, and what Gamma had said.
  struct Frame: Decodable, Equatable {
    let index: Int
    var gamma_class: String?
    var gamma_confidence: Float?
    var gamma_verdict_status: String?
  }
  var status: String?
  var requested: Int?
  var frames: [Frame]?
}

/// What the server says about a pass before its answer is complete.
enum LiveUpdate {
  /// The pass is taken and paid for. Only now may its wide photo follow.
  case accepted
  /// The answer for the photo at `index`, in the order sent. A later one replaces it.
  case leaf(index: Int, Diagnosis)
}

/// Why an upload of a pass did not end in an answer.
enum LiveFailure: Error {
  /// Cut off or turned away for now: the same pass may be sent again and costs nothing more.
  /// `after` is the server's own wait in milliseconds.
  case temporary(after: Int?, cause: Error?)
  /// A used-up allowance or a plan requirement.
  case denied(MeteredDenial)
  /// Sending again does not help.
  case final(Error)

  var denial: MeteredDenial? {
    if case .denied(let denial) = self { return denial }
    return nil
  }
}

/// Builds the requests and reads the answers. Nothing here touches the network.
enum LiveWire {
  static let maxFrames = 8
  static let maxFrameBytes = 1024 * 1024
  /// Far above any answer about one photo. Keeps a broken stream from filling the memory.
  static let maxLineBytes = 1024 * 1024
  static let maxRetryAfterSeconds = 30
  static let eventStream = "application/x-ndjson"
  /// Longer than the server's silence: it writes a line every eight seconds.
  static let timeout: TimeInterval = 60

  /// `POST /api/live/confirm`: the photos as repeated `frames` parts.
  static func confirm(_ frames: [Data], pass: UUID) throws -> URLRequest {
    guard (1...maxFrames).contains(frames.count), frames.allSatisfy(sendable) else {
      throw APIError.invalid
    }
    var request = upload("live/confirm", name: "frames", photos: frames, pass: pass)
    request.setValue(eventStream, forHTTPHeaderField: "Accept")
    return request
  }

  /// `POST /api/live/identify`: one species lookup for the whole plant.
  static func identify(_ photo: Data, pass: UUID, locale: String) throws -> URLRequest {
    guard sendable(photo) else { throw APIError.invalid }
    let language = locale.lowercased().hasPrefix("ru") ? "ru" : "en"
    return upload(
      "live/identify", query: ["organ": "auto", "locale": language], name: "image",
      photos: [photo], pass: pass)
  }

  private static func sendable(_ photo: Data) -> Bool {
    (1...maxFrameBytes).contains(photo.count)
  }

  private static func upload(
    _ path: String, query: [String: String] = [:], name: String, photos: [Data], pass: UUID
  ) -> URLRequest {
    let boundary = UUID().uuidString
    var body = Data()
    for photo in photos {
      body.append(
        Data(
          "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"frame.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
            .utf8))
      body.append(photo)
      body.append(Data("\r\n".utf8))
    }
    body.append(Data("--\(boundary)--\r\n".utf8))
    var request = API.request(
      path, query: query, body: body, type: "multipart/form-data; boundary=\(boundary)")
    request.setValue(pass.uuidString.lowercased(), forHTTPHeaderField: "X-Idempotency-Key")
    request.timeoutInterval = timeout
    return request
  }

  /// Why the server did not take a request. Nil for a 2xx answer, and for a 401, which gets one
  /// token renewal first.
  static func refusal(
    status: Int, header: (String) -> String?, url: URL?, guest: Bool, body: Data
  ) -> LiveFailure? {
    if (200..<300).contains(status) { return nil }
    if let denial = MeteredDenial.read(status: status, header: header, url: url, guest: guest) {
      return .denied(denial)
    }
    let after = header("Retry-After")
      .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
      .map { min(max($0, 1), maxRetryAfterSeconds) * 1000 }
    let error = APIError(status: status, body: body, throttled: after != nil)
    // The daily limit per address names no wait. The request limiter does.
    if status == 429 { return after == nil ? .final(error) : .temporary(after: after, cause: error) }
    return status >= 500 ? .temporary(after: after, cause: error) : .final(error)
  }

  /// A leaf's answer as the pages may show it. `available: false` is an answer: the server has
  /// nothing to say about that photo.
  static func checked(_ result: Diagnosis?) throws -> Diagnosis {
    guard let result, result.available == false || (try? result.validated()) != nil else {
      throw APIError.invalid
    }
    return result
  }

  /// A whole answer in one JSON body, from a server that does not stream.
  static func plain(_ body: Data, frames: Int) throws -> LiveConfirmation {
    let answer = try JSONDecoder().decode(LiveConfirmation.self, from: body)
    let results = answer.results ?? []
    guard let available = answer.available, results.count == (available ? frames : 0) else {
      throw APIError.invalid
    }
    for result in results { _ = try checked(result) }
    return answer
  }
}

/// Reads the streamed answer: one JSON object per line, `accepted`, `leaf`, `wait`, `done` or
/// `error`. An event of a later server is skipped.
struct LiveEventReader {
  private struct Event: Decodable {
    var event: String?
    var index: Int?
    var result: Diagnosis?
    var frontier: LiveFrontier?
    var detail: String?
    var retry: Bool?
  }

  enum Step {
    case update(LiveUpdate)
    case done(LiveConfirmation)
    case nothing
  }

  private var results: [Diagnosis?]

  init(frames: Int) { results = Array(repeating: nil, count: frames) }

  mutating func read(_ line: Data) throws -> Step {
    let event: Event
    do {
      event = try JSONDecoder().decode(Event.self, from: line)
    } catch {
      throw LiveFailure.final(APIError.invalid)
    }
    switch event.event {
    case "accepted":
      return .update(.accepted)
    case "leaf":
      let result = try LiveWire.checked(event.result)
      let index = event.index ?? -1
      if results.indices.contains(index) { results[index] = result }
      return .update(.leaf(index: index, result))
    case "done":
      return .done(
        LiveConfirmation(
          available: true, results: try results.map { try LiveWire.checked($0) },
          frontier: event.frontier))
    case "error":
      if event.retry == true { throw LiveFailure.temporary(after: nil, cause: nil) }
      throw LiveFailure.final(APIError.server(200, event.detail))
    default:
      return .nothing
    }
  }
}

/// Cuts a byte stream into lines. A line counts only with its line feed: what is left at the
/// end was cut off with the connection.
struct LiveLineBuffer {
  private var line = Data()

  /// The finished line, without its end, when `byte` ends one.
  mutating func add(_ byte: UInt8) throws -> Data? {
    guard byte == 0x0A else {
      guard line.count < LiveWire.maxLineBytes else { throw APIError.invalid }
      line.append(byte)
      return nil
    }
    let done = line.last == 0x0D ? line.dropLast() : line
    line = Data()
    return Data(done)
  }
}

/// One HTTP exchange of a live upload.
struct LiveReply {
  let status: Int
  let header: (String) -> String?
  /// The body, empty for an answer that went to `line`.
  let body: Data
}

/// Sends a request. The lines of a successful `application/x-ndjson` answer go to `line` as they
/// arrive, until it returns true. A stream that ends before that is a lost connection.
@MainActor
protocol LiveTransport {
  func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LiveReply
}

#if !canImport(FoundationNetworking)
  /// The transport of the app.
  struct LiveURLSession: LiveTransport {
    func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LiveReply {
      let (bytes, response) = try await URLSession.shared.bytes(for: request)
      guard let http = response as? HTTPURLResponse else { throw APIError.invalid }
      let header = { (name: String) in http.value(forHTTPHeaderField: name) }
      if http.statusCode == 200,
        header("Content-Type")?.lowercased().hasPrefix(LiveWire.eventStream) == true
      {
        var buffer = LiveLineBuffer()
        for try await byte in bytes {
          if let text = try buffer.add(byte), try line(text) {
            return LiveReply(status: http.statusCode, header: header, body: Data())
          }
        }
        throw URLError(.networkConnectionLost)
      }
      var body = Data()
      for try await byte in bytes {
        guard body.count < LiveWire.maxFrames * LiveWire.maxLineBytes else {
          throw APIError.invalid
        }
        body.append(byte)
      }
      return LiveReply(status: http.statusCode, header: header, body: body)
    }
  }
#endif

/// A value that a pass can wait on: whether there is a network, or who is signed in.
@MainActor
final class LiveValue<Value: Equatable> {
  private var listeners = [UUID: AsyncStream<Value>.Continuation]()

  var value: Value {
    didSet { if value != oldValue { listeners.values.forEach { $0.yield(value) } } }
  }

  init(_ value: Value) { self.value = value }

  /// The current value, then every change.
  func values() -> AsyncStream<Value> {
    let id = UUID()
    return AsyncStream { continuation in
      listeners[id] = continuation
      continuation.yield(value)
      continuation.onTermination = { [weak self] _ in
        Task { @MainActor in self?.listeners[id] = nil }
      }
    }
  }

  /// Waits for a value that fits. Nil when the waiting task is cancelled.
  func first(where fits: (Value) -> Bool) async -> Value? {
    for await value in values() where fits(value) { return value }
    return nil
  }
}

/// Whose pass it is. A pass keeps the member that ran it as its owner; a guest's has none.
struct LiveIdentity: Equatable {
  private(set) var phase = AccountPhase.restoring
  /// The member behind an account that cannot be checked right now.
  private var last: String?

  /// The community actor of the signed-in member.
  var member: String? { phase.member?.community_actor_id }

  mutating func update(_ phase: AccountPhase) {
    self.phase = phase
    switch phase {
    case .member(let profile): last = profile.community_actor_id
    case .restoring, .unavailable: break
    case .guest, .verification, .profileRequired: last = nil
    }
  }

  /// False once the member that started a pass is no longer signed in. An account that cannot be
  /// checked right now is not a signed-out one: that happens offline.
  func isCurrent(_ owner: String?) -> Bool {
    guard let owner else { return true }
    switch phase {
    case .member(let profile): return profile.community_actor_id == owner
    case .unavailable: return last == owner
    case .restoring: return true
    case .guest, .verification, .profileRequired: return false
    }
  }
}

/// The network and account side of one live pass. `LiveScanClient` in the app.
@MainActor
protocol LiveUploads: AnyObject {
  /// Whether there is a network.
  var online: LiveValue<Bool> { get }
  var identity: LiveValue<LiveIdentity> { get }

  /// Sends the pass's photos once, as the member `payer` or as a guest. The caller repeats the
  /// call with the same pass after a temporary failure. Every failure is a `LiveFailure`, or a
  /// `CancellationError` when the caller is cancelled.
  func confirm(
    _ frames: [Data], pass: UUID, payer: String?, update: (LiveUpdate) -> Void
  ) async throws -> LiveConfirmation

  /// The pass's species lookup for one metadata-free photo of the whole plant.
  func identify(_ photo: Data, pass: UUID, locale: String, payer: String?) async throws
    -> SpeciesIdentification
}

/// The live uploads of the app. `Session` keeps `identity` and the screens keep `online` up to
/// date; `token` is `API.token`.
@MainActor
final class LiveScanClient: LiveUploads {
  let online = LiveValue(true)
  let identity = LiveValue(LiveIdentity())
  private let transport: LiveTransport
  private let token: (_ fresh: Bool) async -> String?

  init(
    transport: LiveTransport,
    token: @escaping (_ fresh: Bool) async -> String? = { await API.token?($0) }
  ) {
    self.transport = transport
    self.token = token
  }

  func confirm(
    _ frames: [Data], pass: UUID, payer: String?, update: (LiveUpdate) -> Void
  ) async throws -> LiveConfirmation {
    try await failing {
      let request = try LiveWire.confirm(frames, pass: pass)
      var reader = LiveEventReader(frames: frames.count)
      var answer: LiveConfirmation?
      let reply = try await self.send(request, payer: payer) { line in
        switch try reader.read(line) {
        case .update(let event): update(event)
        case .done(let done): answer = done
        case .nothing: break
        }
        return answer != nil
      }
      if let answer { return answer }
      let plain = try LiveWire.plain(reply.body, frames: frames.count)
      if plain.available == true { update(.accepted) }
      return plain
    }
  }

  func identify(_ photo: Data, pass: UUID, locale: String, payer: String?) async throws
    -> SpeciesIdentification
  {
    try await failing {
      let request = try LiveWire.identify(photo, pass: pass, locale: locale)
      let reply = try await self.send(request, payer: payer) { _ in false }
      return try JSONDecoder().decode(SpeciesIdentification.self, from: reply.body)
    }
  }

  /// One request as the member `payer`, with one token renewal, or as a guest. A member's pass
  /// never goes out as a guest's or as another member's: that would charge somebody else.
  private func send(_ request: URLRequest, payer: String?, line: (Data) throws -> Bool)
    async throws -> LiveReply
  {
    guard let payer else {
      return try accepted(try await transport.send(request, line: line), of: request, guest: true)
    }
    let held = try await bearer(payer, fresh: false)
    var signed = request
    signed.setValue("Bearer " + held, forHTTPHeaderField: "Authorization")
    var reply = try await transport.send(signed, line: line)
    if reply.status == 401 {
      let renewed = try await bearer(payer, fresh: true)
      if renewed != held {
        signed.setValue("Bearer " + renewed, forHTTPHeaderField: "Authorization")
        reply = try await transport.send(signed, line: line)
      }
    }
    return try accepted(reply, of: request, guest: false)
  }

  private func accepted(_ reply: LiveReply, of request: URLRequest, guest: Bool) throws
    -> LiveReply
  {
    if let refusal = LiveWire.refusal(
      status: reply.status, header: reply.header, url: request.url, guest: guest, body: reply.body)
    {
      throw refusal
    }
    return reply
  }

  /// The payer's token. `token` itself tries to reach an account service that was out of reach,
  /// so without a token the account is either still unreachable or gone.
  private func bearer(_ payer: String, fresh: Bool) async throws -> String {
    guard identity.value.isCurrent(payer) else { throw APIError.signInRequired }
    let token = await token(fresh)
    try Task.checkCancellation()
    guard identity.value.isCurrent(payer) else { throw APIError.signInRequired }
    guard let token, identity.value.member == payer else {
      throw LiveFailure.temporary(after: nil, cause: APIError.unavailable)
    }
    return token
  }

  /// Turns every error into the failure that says whether to send the pass again.
  private func failing<T>(_ call: () async throws -> T) async throws -> T {
    do {
      return try await call()
    } catch {
      // A connection that dies can cancel the request and not the caller.
      try Task.checkCancellation()
      switch error {
      case let failure as LiveFailure: throw failure
      case is URLError, is CancellationError: throw LiveFailure.temporary(after: nil, cause: error)
      default: throw LiveFailure.final(error)
      }
    }
  }
}
