import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The two uploads of a pass, against a scripted server: the rules of Android's
/// `LiveScanRepositoryNetworkTest`.
@MainActor
final class LiveWireTests: XCTestCase {
  private let pass = UUID(uuidString: "3F2B8C1E-7A4D-4E6F-9B0A-1C2D3E4F5A6B")!
  private let photo = Data("only-sanitized-pixels".utf8)
  private let server = Server()
  private let account = Account()
  private lazy var client = LiveScanClient(transport: server) { [account] in
    await account.token(fresh: $0)
  }

  /// Answers one request after another, and keeps what was sent.
  @MainActor
  private final class Server: LiveTransport {
    enum Answer {
      case plain(Int, [String: String] = [:], String = "{}")
      case stream([String], cut: String = "")
      case lost(Error)
    }
    var answers = [Answer]()
    private(set) var requests = [URLRequest]()

    func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LiveReply {
      requests.append(request)
      await Task.yield()
      switch answers.removeFirst() {
      case .plain(let status, let headers, let body):
        return LiveReply(status: status, header: { headers[$0] }, body: Data(body.utf8))
      case .stream(let lines, let cut):
        var buffer = LiveLineBuffer()
        for byte in (lines.map { $0 + "\n" }.joined() + cut).utf8 {
          if let text = try buffer.add(byte), try line(text) {
            return LiveReply(status: 200, header: { _ in nil }, body: Data())
          }
        }
        throw URLError(.networkConnectionLost)
      case .lost(let error):
        throw error
      }
    }
  }

  /// The member's session as `Session` runs it: a renewal can fail, or end the session.
  @MainActor
  private final class Account {
    var identity: LiveValue<LiveIdentity>?
    var held: String?
    var renewed: (() -> String?)?
    private(set) var renewals = 0

    func signIn(_ actor: String) {
      held = "access-1"
      set(.member(AccountProfile(nickname: "Fern", community_actor_id: actor)))
    }

    func set(_ phase: AccountPhase) { identity?.value.update(phase) }

    func token(fresh: Bool) async -> String? {
      if !fresh, let held { return held }
      renewals += 1
      held = renewed?()
      return held
    }
  }

  override func setUp() async throws {
    account.identity = client.identity
    account.signIn("owner")
  }

  private func body(family: String? = nil) -> String {
    let answer = liveAnswer("leaf_spot", 0.9).with {
      $0.family = family
      $0.scan_id = "scan"
    }
    return json(answer)
  }

  private func accepted(_ frames: Int = 1) -> String { #"{"event":"accepted","frames":\#(frames)}"# }
  private func leaf(_ index: Int, family: String? = nil) -> String {
    #"{"event":"leaf","index":\#(index),"result":\#(body(family: family))}"#
  }
  private let done =
    #"{"event":"done","frontier":{"status":"not_needed","requested":0,"frames":[]}}"#
  private let quota = [
    "X-PlantDiseases-Plan": "free", "X-Quota-Limit": "3", "X-Quota-Remaining": "0",
    "X-Quota-Reset-At": "2026-08-27T00:00:00Z",
  ]

  private func confirm(_ frames: [Data]? = nil, payer: String? = "owner") async throws
    -> LiveConfirmation
  {
    try await client.confirm(frames ?? [photo], pass: pass, payer: payer) { _ in }
  }

  private func failure(_ call: () async throws -> Any, line: UInt = #line) async -> LiveFailure? {
    do {
      _ = try await call()
      XCTFail("an error was expected", line: line)
    } catch let failure as LiveFailure {
      return failure
    } catch {
      XCTFail("\(error)", line: line)
    }
    return nil
  }

  private func isFinal(_ failure: LiveFailure?) -> Bool {
    if case .final = failure { return true }
    return false
  }

  private func isTemporary(_ failure: LiveFailure?) -> Bool {
    if case .temporary = failure { return true }
    return false
  }

  private func isSignIn(_ failure: LiveFailure?) -> Bool {
    if case .final(APIError.signInRequired) = failure { return true }
    return false
  }

  private func text(_ request: URLRequest) -> String {
    String(decoding: request.httpBody ?? Data(), as: UTF8.self)
  }

  func testConfirmSendsAllPhotosInOrderUnderThePassAcrossARenewal() async throws {
    account.renewed = { "access-2" }
    server.answers = [
      .plain(401), .plain(200, [:], #"{"available":true,"results":[\#(body()),\#(body())]}"#),
    ]
    let answer = try await confirm([Data("first-frame".utf8), Data("second-frame".utf8)])
    XCTAssertEqual(answer.results?.count, 2)
    XCTAssertEqual(server.requests.count, 2)
    XCTAssertEqual(
      server.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
      ["Bearer access-1", "Bearer access-2"])
    for request in server.requests {
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.url?.path, "/api/live/confirm")
      XCTAssertEqual(
        request.value(forHTTPHeaderField: "X-Idempotency-Key"),
        "3f2b8c1e-7a4d-4e6f-9b0a-1c2d3e4f5a6b")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/x-ndjson")
      let text = text(request)
      XCTAssertEqual(text.components(separatedBy: "name=\"frames\"; filename=\"frame.jpg\"").count, 3)
      XCTAssertEqual(text.components(separatedBy: "Content-Type: image/jpeg").count, 3)
      let first = try XCTUnwrap(text.range(of: "first-frame"))
      let second = try XCTUnwrap(text.range(of: "second-frame"))
      XCTAssertLessThan(first.lowerBound, second.lowerBound)
      let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
      let boundary = try XCTUnwrap(type.components(separatedBy: "boundary=").last)
      XCTAssertTrue(text.hasSuffix("\r\n--\(boundary)--\r\n"))
    }
  }

  func testIdentifySendsOneWholePhotoUnderThePass() async throws {
    server.answers = [
      .plain(
        200, [:],
        #"{"available":true,"organ":"auto","results":[{"scientific_name":"Ficus elastica","score":0.92}]}"#)
    ]
    let answer = try await client.identify(photo, pass: pass, locale: "ru-RU", payer: "owner")
    XCTAssertEqual(answer.results?.first?.scientific_name, "Ficus elastica")
    let request = try XCTUnwrap(server.requests.first)
    XCTAssertEqual(request.url?.path, "/api/live/identify")
    XCTAssertEqual(request.url?.query, "locale=ru&organ=auto")
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "X-Idempotency-Key"), pass.uuidString.lowercased())
    XCTAssertEqual(text(request).components(separatedBy: "name=\"image\"").count, 2)
    XCTAssertFalse(text(request).contains("frames"))
    XCTAssertEqual(
      try LiveWire.identify(photo, pass: pass, locale: "de").url?.query, "locale=en&organ=auto")
  }

  func testInvalidPhotosNeverLeaveThePhone() async {
    let big = Data(count: 1024 * 1024 + 1)
    for batch in [[], [Data()], Array(repeating: photo, count: 9), [photo, big]] {
      let error = await failure { try await self.confirm(batch) }
      XCTAssertTrue(isFinal(error))
    }
    for image in [Data(), big] {
      let error = await failure {
        try await self.client.identify(image, pass: self.pass, locale: "en", payer: "owner")
      }
      XCTAssertTrue(isFinal(error))
    }
    XCTAssertTrue(server.requests.isEmpty)
    XCTAssertNoThrow(
      try LiveWire.confirm(
        Array(repeating: Data(count: 1024 * 1024), count: 8), pass: pass))
  }

  func testAGuestSendsBothUploadsWithoutTheMembersToken() async throws {
    server.answers = [
      .stream([accepted(), leaf(0), done]), .plain(200, [:], #"{"available":true,"results":[]}"#),
      .plain(401),
    ]
    // Somebody signs in while a guest's pass is on its way: it stays the guest's.
    _ = try await confirm(payer: nil)
    _ = try await client.identify(photo, pass: pass, locale: "en", payer: nil)
    // Without the open switch the server asks a guest to sign in. That is final.
    let closed = await failure { try await self.confirm(payer: nil) }
    XCTAssertTrue(isSignIn(closed))
    XCTAssertEqual(server.requests.count, 3)
    XCTAssertTrue(
      server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    XCTAssertEqual(account.renewals, 0)
  }

  func testAnotherMembersPassIsNeverUploaded() async {
    let stale = await failure { try await self.confirm(payer: "somebody else") }
    XCTAssertTrue(isSignIn(stale))
    // The account changes while its token is being renewed.
    server.answers = [.plain(401)]
    account.renewed = { [account] in
      account.signIn("another")
      return "access-other"
    }
    let changed = await failure { try await self.confirm() }
    XCTAssertTrue(isSignIn(changed))
    XCTAssertEqual(server.requests.count, 1)
  }

  func testAnAccountThatCannotBeCheckedKeepsItsPass() async throws {
    server.answers = [.plain(401)]
    account.renewed = { [account] in
      account.set(.unavailable)
      return nil
    }
    // The first renewal fails and locks the account. The next try cannot send without it.
    for _ in 0..<2 {
      let error = await failure { try await self.confirm() }
      XCTAssertTrue(isTemporary(error))
    }
    XCTAssertEqual(server.requests.count, 1)
    XCTAssertTrue(client.identity.value.isCurrent("owner"))
    XCTAssertFalse(client.identity.value.isCurrent("somebody else"))

    account.renewed = { [account] in
      account.signIn("owner")
      return "access-2"
    }
    server.answers = [.stream([accepted(), leaf(0), done])]
    _ = try await confirm()
    XCTAssertEqual(
      server.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer access-2")
  }

  func testARevokedAccountLosesItsPass() async {
    server.answers = [.plain(401)]
    account.renewed = { [account] in
      account.set(.guest)
      return nil
    }
    let error = await failure { try await self.confirm() }
    XCTAssertTrue(isSignIn(error))
    XCTAssertFalse(client.identity.value.isCurrent("owner"))
  }

  func testARenewedTokenIsRefusedOnlyOnce() async {
    account.renewed = { "access-2" }
    server.answers = [.plain(401), .plain(401)]
    let error = await failure { try await self.confirm() }
    XCTAssertTrue(isSignIn(error))
    XCTAssertEqual(server.requests.count, 2)
    XCTAssertEqual(account.renewals, 1)
  }

  func testTheStreamReportsEveryLeafAndEndsAsOneBatch() async throws {
    server.answers = [
      .stream([
        accepted(2), leaf(1), #"{"event":"wait"}"#, #"{"event":"something_new","value":1}"#,
        leaf(0), leaf(1, family: "frontier"), leaf(7) + "\r",
        #"{"event":"done","frontier":{"status":"ran","requested":1,"frames":[{"index":1}]}}"#,
      ])
    ]
    var seen = [String]()
    let answer = try await client.confirm([photo, photo], pass: pass, payer: "owner") { update in
      switch update {
      case .accepted: seen.append("accepted")
      case .leaf(let index, let result): seen.append("\(index) \(result.family ?? "none")")
      }
    }
    XCTAssertEqual(seen, ["accepted", "1 none", "0 none", "1 frontier", "7 none"])
    XCTAssertEqual(answer.available, true)
    XCTAssertEqual(answer.results?.map(\.family), [nil, "frontier"])
    XCTAssertEqual(answer.frontier?.status, "ran")
    XCTAssertEqual(answer.frontier?.frames?.map(\.index), [1])
  }

  func testAPlainAnswerCountsAsTakenOnlyWhenTheLiveScanIsAvailable() async throws {
    for (body, taken) in [
      (#"{"available":true,"results":[\#(body())]}"#, 1), (#"{"available":false}"#, 0),
    ] {
      server.answers = [.plain(200, ["Content-Type": "application/json"], body)]
      var updates = 0
      let answer = try await client.confirm([photo], pass: pass, payer: "owner") { _ in
        updates += 1
      }
      XCTAssertEqual(answer.available, taken == 1)
      XCTAssertEqual(updates, taken)
    }
  }

  func testACutOffOrBusyAnswerCanBeSentAgain() async {
    let temporary: [(Server.Answer, Int?)] = [
      (.lost(URLError(.timedOut)), nil), (.lost(URLError(.notConnectedToInternet)), nil),
      // A dying connection may look like a cancelled request. The caller was not cancelled.
      (.lost(CancellationError()), nil), (.lost(URLError(.cancelled)), nil),
      (.stream([accepted(), leaf(0)]), nil),
      (.stream([accepted(), leaf(0)], cut: String(done.dropLast(5))), nil),
      (.stream([accepted(), #"{"event":"error","detail":"x","retry":true}"#]), nil),
      (.plain(502), nil), (.plain(504), nil), (.plain(503, ["Retry-After": "3"]), 3_000),
      (.plain(503, ["Retry-After": "900"]), 30_000), (.plain(503, ["Retry-After": "0"]), 1_000),
      (.plain(429, ["Retry-After": " 2 "]), 2_000),
    ]
    for (index, (answer, wait)) in temporary.enumerated() {
      server.answers = [answer]
      let error = await failure { try await self.confirm() }
      guard case .temporary(let after, _) = error else { return XCTFail("\(index)") }
      XCTAssertEqual(after, wait, "\(index)")
      // The caller decides about the retry. No layer below repeats the upload.
      XCTAssertEqual(server.requests.count, index + 1)
    }
  }

  func testARefusedOrFailedPassIsFinal() async {
    let refusals: [Server.Answer] =
      [400, 403, 409, 413].map { .plain($0) } + [
        // The daily limit per address: a 429 without a wait.
        .plain(429),
        .stream([accepted(), #"{"event":"error","detail":"live_analysis_failed","retry":false}"#]),
        .stream([accepted(), done]),
        .stream([accepted(), #"{"event":"leaf","index":0,"result":{}}"#]),
        .stream([accepted(), #"{"event":"leaf","index":0}"#]),
        .stream([accepted(), "not json"]),
        .plain(200, [:], #"{"available":true,"results":[]}"#),
        .plain(200, [:], #"{"available":true,"results":[{}]}"#),
        .plain(200, [:], #"{"available":false,"results":[\#(body())]}"#),
        .plain(200, [:], "{}"),
      ]
    for (index, answer) in refusals.enumerated() {
      server.answers = [answer]
      let error = await failure { try await self.confirm() }
      XCTAssertTrue(isFinal(error), "\(index)")
    }
    XCTAssertEqual(server.requests.count, refusals.count)
  }

  func testAUsedUpAllowanceIsTheLiveScansOwn() async {
    for (payer, status) in [("owner", 429), (nil, 429), (nil, 402)] as [(String?, Int)] {
      server.answers = [.plain(status, quota), .plain(status, quota)]
      let photos = await failure { try await self.confirm(payer: payer) }
      let name = await failure {
        try await self.client.identify(self.photo, pass: self.pass, locale: "en", payer: payer)
      }
      for error in [photos, name] {
        XCTAssertEqual(error?.denial?.feature, .liveScan)
        XCTAssertEqual(error?.denial?.guest, payer == nil)
        XCTAssertEqual(error?.denial?.status, status)
      }
    }
  }

  func testAnUnavailableSpeciesLookupIsAnAnswer() async throws {
    server.answers = [
      .plain(200, [:], #"{"available":false,"results":[],"source":"skipped_nap","organ":"auto"}"#)
    ]
    let answer = try await client.identify(photo, pass: pass, locale: "en", payer: "owner")
    XCTAssertEqual(answer.outcome, .notAPlant)
    XCTAssertNil(LiveSession.species(answer))
  }

  func testAPhotoWithoutAnAnswerIsPartOfAStream() throws {
    var reader = LiveEventReader(frames: 1)
    _ = try reader.read(Data(#"{"event":"leaf","index":0,"result":{"available":false}}"#.utf8))
    guard case .done(let answer) = try reader.read(Data(done.utf8)) else { return XCTFail() }
    XCTAssertEqual(answer.results?.first?.available, false)
  }

  func testALineIsLimitedAndEndsWithItsLineFeed() throws {
    var buffer = LiveLineBuffer()
    XCTAssertNil(try buffer.add(0x61))
    XCTAssertNil(try buffer.add(0x0D))
    XCTAssertEqual(try buffer.add(0x0A), Data([0x61]))
    XCTAssertEqual(try buffer.add(0x0A), Data())
    for _ in 0..<LiveWire.maxLineBytes { _ = try buffer.add(0x61) }
    XCTAssertThrowsError(try buffer.add(0x61))
  }

  func testOnlyAMemberThatSignedOutLosesAPass() {
    let member = AccountProfile(nickname: "Fern", community_actor_id: "owner")
    var identity = LiveIdentity()
    XCTAssertNil(identity.member)
    // While the stored account is being restored, nobody has signed out.
    XCTAssertTrue(identity.isCurrent("owner"))
    identity.update(.unavailable)
    XCTAssertFalse(identity.isCurrent("owner"), "nobody knows whose account it is")
    identity.update(.member(member))
    XCTAssertEqual(identity.member, "owner")
    XCTAssertTrue(identity.isCurrent("owner"))
    XCTAssertFalse(identity.isCurrent("somebody else"))
    identity.update(.unavailable)
    XCTAssertNil(identity.member)
    XCTAssertTrue(identity.isCurrent("owner"))
    XCTAssertFalse(identity.isCurrent("somebody else"))
    for phase in [AccountPhase.guest, .profileRequired(nickname: nil)] {
      identity.update(.member(member))
      identity.update(phase)
      XCTAssertFalse(identity.isCurrent("owner"))
      XCTAssertTrue(identity.isCurrent(nil))
      identity.update(.unavailable)
      XCTAssertFalse(identity.isCurrent("owner"), "a signed-out member does not come back")
    }
  }

  func testAValueTellsItsListenersEveryChangeOnce() async {
    let value = LiveValue(1)
    let task = Task { await value.first { $0 == 3 } }
    for _ in 0..<5 { await Task.yield() }
    value.value = 2
    value.value = 3
    let found = await task.value
    XCTAssertEqual(found, 3)
    let waiting = Task { await value.first { $0 == 9 } }
    for _ in 0..<5 { await Task.yield() }
    waiting.cancel()
    let cancelled = await waiting.value
    XCTAssertNil(cancelled)
  }
}
