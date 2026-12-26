import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Trim third photos before second ones, starting at the low-risk end of each round.
struct LeafParts {
  static let maximum = 11 * 1024 * 1024
  let frames: [LeafPhoto]
  let views: [Int]?

  init(_ photos: [LeafPhoto], limit: Int = maximum) {
    var groups = photos.map { [$0] + ($0.others ?? []) }
    var bytes = groups.flatMap { $0 }.reduce(0) { $0 + $1.jpeg.count }
    while bytes > limit, let most = groups.map(\.count).max(), most > 1,
      let last = groups.lastIndex(where: { $0.count == most }) {
      bytes -= groups[last].removeLast().jpeg.count
    }
    frames = groups.flatMap { $0 }
    views = groups.contains { $0.count > 1 } ? groups.map(\.count) : nil
  }
}

/// Why a sent pass has no answer yet.
enum LeafTrouble: Error {
  /// The connection broke, or the account of this phone cannot be checked. The same photos may
  /// go again and cost nothing more.
  case lost
  /// The server turned them away for now and may name the seconds to wait.
  case busy(after: Int?)
  /// A used-up allowance or a plan requirement. The pass can go again on another account.
  case denied(MeteredDenial)
  /// Sending again does not help.
  case refused(Error)

  /// The wait before the next attempt when `turn` seconds are due. Nil: it does not go by itself.
  func pause(_ turn: Int) -> Int? {
    switch self {
    case .lost: return turn
    case .busy(let after): return after ?? turn
    case .denied, .refused: return nil
    }
  }

  /// The same pass can go again now: its failure can pass, or the refused guest has signed in
  /// since.
  func resends(signedIn: Bool) -> Bool {
    switch self {
    case .lost, .busy: return true
    case .denied(let denial): return denial.guest && signedIn
    case .refused: return false
    }
  }

  /// Closing the page ends a check that runs (no `trouble` yet) or can still be sent again, and
  /// its photos and answers are kept nowhere else until there is a result.
  static func asksBeforeClosing(_ trouble: LeafTrouble?, signedIn: Bool) -> Bool {
    trouble?.resends(signedIn: signedIn) != false
  }

  /// Android's title and text (`LiveProblem`), by resource name. `accepted`: the server had
  /// taken the photos.
  func text(accepted: Bool) -> (title: String, body: String) {
    switch self {
    case .lost where accepted: return ("live_scan_no_answer_title", "live_scan_no_answer")
    case .lost: return ("live_scan_not_sent_title", "live_scan_not_sent")
    case .busy: return ("live_scan_busy_title", "live_scan_busy")
    case .denied(let denial):
      let copy = LimitDialog.FeatureCopy.of(denial.feature)
      return (copy.title, copy.body)
    case .refused(APIError.server(409, _)): return ("live_scan_already_used_title", "live_scan_already_used")
    case .refused(APIError.quota): return ("live_scan_network_limit_title", "live_scan_network_limit")
    case .refused: return ("live_scan_check_failed_title", "live_scan_check_failed")
    }
  }

  /// Nil for a 2xx answer. An account that is still being checked cannot be told to stay out.
  static func read(_ reply: LeafReply, url: URL?, guest: Bool, settled: Bool) -> LeafTrouble? {
    if (200..<300).contains(reply.status) { return nil }
    if let denial = MeteredDenial.read(status: reply.status, header: reply.header, url: url, guest: guest) {
      return .denied(denial)
    }
    let after = reply.header("Retry-After")
      .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }.map { min(max($0, 1), 30) }
    switch reply.status {
    case 500, 502, 503, 504: return .busy(after: after)
    // The daily limit of an address names no wait, unlike the limit on requests a minute.
    case 429 where after != nil: return .busy(after: after)
    case 401 where !settled, 403 where !settled: return .lost
    default: return .refused(APIError(status: reply.status, body: reply.body))
    }
  }
}

/// The account that pays for the pass is no longer signed in. No server has refused anything.
struct LeafPayerGone: Error {}

struct LeafReply {
  let status: Int
  let header: (String) -> String?
  /// Empty for an answer that went out line by line.
  var body = Data()
}

/// The network, the clock and the account of an upload.
@MainActor
protocol LeafLink {
  var account: AccountPhase { get }
  /// The signed-in member's token, nil for a guest or an account service out of reach.
  func token(_ fresh: Bool) async -> String?
  /// Sends once. The lines of a streamed answer go to `line` as they arrive, until it returns
  /// true.
  func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LeafReply
  func sleep(_ seconds: Int) async throws
}

/// Cuts a stream into lines. What has no line feed at the end was cut off with the connection.
struct LeafLines {
  static let limit = 1024 * 1024
  private var line = Data()

  mutating func add(_ byte: UInt8) throws -> Data? {
    if byte == 0x0A {
      defer { line = Data() }
      return line
    }
    guard line.count < Self.limit else { throw APIError.invalid }
    line.append(byte)
    return nil
  }
}

/// One finished pass on its way to the server. Every attempt carries the same id and photos, so
/// the server charges the pass once and repeats the answers it already has.
@MainActor
final class LeafUpload {
  static let longCheckSeconds = 50
  private struct Event: Decodable {
    struct Row: Decodable {
      let value: Diagnosis
      init(from decoder: Decoder) throws {
        value = (try? Diagnosis(from: decoder)) ?? Diagnosis(available: false)
      }
    }
    let event: String
    var index: Int?
    var result: Row?
    var frontier: LeafBatch.Frontier?
    var retry: Bool?
  }
  private enum Payer: Equatable { case guest, member(String) }

  let batch: LeafSubmission
  /// The member whose pass it is. A guest's pass has none.
  let owner: String?
  /// The answers so far, in the order of the leaves.
  private(set) var answers: [Diagnosis?]
  /// The server has taken the photos and paid for the pass.
  private(set) var accepted = false
  private let link: LeafLink
  /// Who is charged. Fixed with the first attempt: a resend as somebody else costs another scan.
  private var payer: Payer?

  init(_ batch: LeafSubmission, owner: String?, link: LeafLink) {
    self.batch = batch
    self.owner = owner
    self.link = link
    answers = Array(repeating: nil, count: batch.photos.count)
  }

  /// Sends the photos, again by itself after a failure that can pass. `update` hears of every
  /// new answer. Throws a `LeafTrouble`, or `CancellationError` when the caller is cancelled.
  func confirm(update: () -> Void) async throws -> LeafRecord {
    try await confirm(checking: { _ in }, update: update)
  }

  func confirm(checking: (Bool) -> Void, update: () -> Void) async throws -> LeafRecord {
    try await repeated([1, 2, 4, 8]) {
      defer { checking(false) }
      return try await attempt(checking, update)
    }
  }

  /// The species of the whole plant, for the same pass and charge. Only after its leaves. Sent
  /// again like them, but its name is worth less waiting.
  func identify(locale: String) async throws -> SpeciesIdentification? {
    guard let request = batch.identify(locale: locale) else { return nil }
    return try await repeated([1, 2]) {
      try await reading {
        try JSONDecoder().decode(SpeciesIdentification.self, from: try await self.send(request) { _ in false }.body)
      }
    }
  }

  /// Calls again after each of `waits`, or after the server's own wait, while the failure can pass.
  private func repeated<T>(_ waits: [Int], _ call: () async throws -> T) async throws -> T {
    for wait in waits {
      do { return try await call() } catch let trouble as LeafTrouble {
        guard let pause = trouble.pause(wait) else { throw trouble }
        try await link.sleep(pause)
      }
    }
    return try await call()
  }

  private func attempt(_ checking: (Bool) -> Void, _ update: () -> Void) async throws -> LeafRecord {
    try await reading {
      var done: LeafBatch?
      let batch = self.batch
      let request = try await Task.detached(priority: .userInitiated) { try batch.confirm() }.value
      let reply = try await self.send(request) { line in
        guard !line.isEmpty else { return false }
        let event = try JSONDecoder().decode(Event.self, from: line)
        switch event.event {
        case "accepted":
          self.accepted = true
          checking(true)
        case "leaf":
          guard let i = event.index, self.answers.indices.contains(i) else { throw APIError.invalid }
          self.answers[i] = event.result?.value ?? Diagnosis(available: false)
          update()
        case "done":
          done = LeafBatch(available: true, results: self.answers.map { $0 ?? Diagnosis(available: false) },
                           frontier: event.frontier)
        case "error":
          throw event.retry == true ? LeafTrouble.busy(after: nil) : LeafTrouble.refused(APIError.invalid)
        default: break
        }
        return done != nil
      }
      if done == nil {
        guard !reply.body.isEmpty else { throw LeafTrouble.lost }
        let plain = try JSONDecoder().decode(LeafBatch.self, from: reply.body)
        // Said before the photos are read or the pass is charged.
        guard plain.available else { throw LeafTrouble.busy(after: nil) }
        done = plain
      }
      guard let done else { throw APIError.invalid }
      return try batch.merge(done)
    }
  }

  /// One request, as the payer, with one renewal of a token the server no longer takes.
  private func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LeafReply {
    var held = try await sign(false)
    var request = request
    func go() async throws -> LeafReply {
      request.setValue(held.map { "Bearer " + $0 }, forHTTPHeaderField: "Authorization")
      return try await link.send(request, line: line)
    }
    var reply = try await go()
    if reply.status == 401, let old = held {
      held = try await sign(true)
      if held != old { reply = try await go() }
    }
    let trouble = LeafTrouble.read(reply, url: request.url, guest: held == nil, settled: link.account.settled)
    if case .denied? = trouble { payer = nil }
    if let trouble { throw trouble }
    return reply
  }

  /// The payer's token, or nil for a guest. A member's pass never goes out without it: that
  /// would charge somebody else. A stored sign-in that cannot be checked yet may be a member's.
  private func sign(_ fresh: Bool) async throws -> String? {
    if payer == .guest { return nil }
    let token = await link.token(fresh)
    try Task.checkCancellation()
    guard link.account.holds(owner) else { throw LeafPayerGone() }
    let member = link.account.member?.community_actor_id
    switch (payer, token, member) {
    case (.member(let payer), .some(let token), .some(let member)) where payer == member: return token
    case (.member, _, _) where link.account.settled: throw LeafPayerGone()
    case (.member, _, _): throw LeafTrouble.lost
    case (_, .some(let token), .some(let member)):
      payer = .member(member)
      return token
    default:
      guard owner == nil, link.account.settled else { throw LeafTrouble.lost }
      payer = .guest
      return nil
    }
  }

  private func reading<T>(_ call: () async throws -> T) async throws -> T {
    do { return try await call() } catch {
      // A connection that dies can cancel the request and not the caller.
      try Task.checkCancellation()
      switch error {
      case let trouble as LeafTrouble: throw trouble
      case is URLError, is CancellationError: throw LeafTrouble.lost
      default: throw LeafTrouble.refused(error)
      }
    }
  }
}
