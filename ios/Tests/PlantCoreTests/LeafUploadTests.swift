import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PlantCore

@MainActor
private final class FakeLink: LeafLink {
  enum Turn {
    case lines([String], type: String = "application/x-ndjson")
    case cut([String])
    case plain(Int, String, [String: String] = [:])
    case fail(Error)
  }
  var account: AccountPhase
  var turns: [Turn]
  var tokens = ["a": "token-a", "b": "token-b"]
  private(set) var sent = [URLRequest]()
  private(set) var waits = [Int]()
  private(set) var renewals = 0
  var slept: () -> Void = {}
  var renewed: () -> Void = {}

  init(_ account: AccountPhase, _ turns: [Turn]) {
    self.account = account
    self.turns = turns
  }

  func token(_ fresh: Bool) async -> String? {
    if fresh {
      renewals += 1
      renewed()
    }
    guard let id = account.member?.community_actor_id, let token = tokens[id] else { return nil }
    return fresh ? token + "-new" : token
  }

  func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LeafReply {
    sent.append(request)
    guard !turns.isEmpty else { throw URLError(.notConnectedToInternet) }
    switch turns.removeFirst() {
    case .lines(let lines, _):
      for text in lines where try line(Data(text.utf8)) { break }
      return LeafReply(status: 200, header: { _ in nil })
    case .cut(let lines):
      for text in lines where try line(Data(text.utf8)) { return LeafReply(status: 200, header: { _ in nil }) }
      throw URLError(.networkConnectionLost)
    case .plain(let status, let body, let headers):
      return LeafReply(status: status, header: { headers[$0] }, body: Data(body.utf8))
    case .fail(let error): throw error
    }
  }

  func sleep(_ seconds: Int) async throws {
    waits.append(seconds)
    slept()
    try Task.checkCancellation()
  }
}

@MainActor
final class LeafUploadTests: XCTestCase {
  nonisolated static func profile(_ id: String) -> AccountProfile {
    AccountProfile(nickname: "Fern", community_actor_id: id)
  }
  private let member = AccountPhase.member(LeafUploadTests.profile("a"))
  private let quota = ["X-PlantDiseases-Plan": "free", "X-Quota-Limit": "3", "X-Quota-Remaining": "0",
                       "X-Quota-Reset-At": "2026-12-25T00:00:00Z"]
  private let whole = [#"{"event":"accepted","frames":2}"#, LeafUploadTests.leaf(0), #"{"event":"wait"}"#,
                       LeafUploadTests.leaf(1, "healthy"), #"{"event":"done","frontier":{"status":"not_needed"}}"#]

  nonisolated private static func json(_ value: Diagnosis) -> String {
    String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self)
  }
  nonisolated private static func leaf(_ index: Int, _ key: String = "pests", _ score: Float = 0.9) -> String {
    #"{"event":"leaf","index":\#(index),"result":\#(json(LeafFake.answer(key, score)))}"#
  }
  private func upload(_ link: FakeLink, owner: String? = nil, leaves: Int = 2) -> LeafUpload {
    let photos = (0..<leaves).map { LeafPhoto(id: $0, time: 0, target: LeafFake.box, jpeg: LeafFake.jpeg(tag: $0)) }
    let batch = LeafSubmission(photos: photos, overview: LeafFake.jpeg(), outlines: [], metrics: LeafMetrics())
    return LeafUpload(batch, owner: owner, link: link)
  }
  private func trouble(_ upload: LeafUpload) async -> LeafTrouble? {
    do {
      _ = try await upload.confirm {}
      return nil
    } catch { return error as? LeafTrouble }
  }
  private func isLost(_ trouble: LeafTrouble?) -> Bool {
    if case .lost? = trouble { return true }
    return false
  }
  private func refusal(_ trouble: LeafTrouble?) -> Error? {
    if case .refused(let error)? = trouble { return error }
    return nil
  }

  func testStreamIsIndexedByLeafAndFrontierMayChangeTheLead() async throws {
    func result(_ family: String, _ lead: Int) -> String {
      var d = LeafFake.answer()
      d.family = family
      d.requested_family = family
      d.views = LeafViews(judged: 3, agree: lead == 0 ? 2 : nil, lead: lead)
      return #"{"event":"leaf","index":0,"result":\#(Self.json(d))}"#
    }
    let link = FakeLink(.guest, [.lines([result("gamma", 0), #"{"event":"wait"}"#, result("frontier", 2),
                                         #"{"event":"done"}"#])])
    var photo = LeafPhoto(id: 1, time: 0, target: LeafFake.box, jpeg: LeafFake.jpeg())
    photo.others = [1,2].map { LeafPhoto(id: 1, time: $0, target: LeafFake.box, jpeg: LeafFake.jpeg(tag: $0)) }
    let batch = LeafSubmission(photos: [photo], overview: nil, outlines: [], metrics: LeafMetrics())
    let upload = LeafUpload(batch, owner: nil, link: link)
    var times = [Int]()
    let record = try await upload.confirm { times.append(batch.photos[0].leading(upload.answers[0]).time) }
    XCTAssertEqual(times, [0,2])
    XCTAssertEqual(record.photos.map(\.time), [2])
    XCTAssertEqual(record.photos[0].others?.map(\.time), [0,1])
    XCTAssertEqual(link.sent.first?.url?.query, "views=3")
    XCTAssertEqual(LeafUpload.longCheckSeconds, 50)
  }

  private var staff: FakeLink.Turn {
    .plain(200, #"{"available":true,"roles":[{"role":"admin"}]}"#)
  }

  private func deliver(_ archive: LeafArchive, _ link: FakeLink, saved: UUID? = nil,
                       confirmed: Bool = false, demo: Bool = false) async {
    await LeafReports.deliver(archive, link: link, member: "a", owner: "scope", demo: demo,
                              saved: saved, confirmed: confirmed)
  }

  func testOnlySavedAdminPassesSendTheExportOnce() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root)
    let link = FakeLink(member, [.plain(200, #"{"stored":true}"#)])
    let record = LeafFake.record([("s", 1)])
    await deliver(archive, link, saved: record.id, confirmed: true)
    try await archive.save(record, thumbnails: [])
    await deliver(archive, link, saved: record.id)
    await deliver(archive, link, saved: record.id, confirmed: true, demo: true)
    link.account = .guest
    await deliver(archive, link, saved: record.id, confirmed: true)
    link.account = .member(Self.profile("b"))
    await deliver(archive, link, saved: record.id, confirmed: true)
    XCTAssertTrue(link.sent.isEmpty)
    link.account = member
    await deliver(archive, link, saved: record.id, confirmed: true)
    await deliver(archive, link, saved: record.id, confirmed: true)
    await deliver(archive, link)
    XCTAssertEqual(link.sent.count, 1)
    let request = try XCTUnwrap(link.sent.first)
    XCTAssertEqual(request.url?.path, "/api/live/report")
    XCTAssertEqual(request.url?.query, "platform=ios")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-a")
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Idempotency-Key"), record.id.uuidString)
    XCTAssertEqual(request.httpBody, try record.metrics.json())
  }

  func testTransientFailuresRetryAfterRelaunchWithTheSameKey() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root)
    let record = LeafFake.record([("s", 1)])
    try await archive.save(record, thumbnails: [])
    let link = FakeLink(member, [.fail(URLError(.networkConnectionLost)), staff, .plain(500, "{}"),
                                 staff, .plain(200, #"{"stored":false}"#), staff, .plain(200, #"{"stored":true}"#)])
    await deliver(archive, link, saved: record.id, confirmed: true)
    let other = try await archive.reports(for: "different")
    XCTAssertTrue(other.isEmpty)
    for _ in 0..<4 { await deliver(LeafArchive(root: root), link) }
    XCTAssertEqual(link.sent.count, 7)
    let posts = link.sent.filter { $0.httpMethod == "POST" }
    XCTAssertEqual(posts.count, 4)
    for post in posts {
      XCTAssertEqual(post.value(forHTTPHeaderField: "X-Idempotency-Key"), record.id.uuidString)
      XCTAssertEqual(post.httpBody, try record.metrics.json())
    }
  }

  func testReportStopsAfterEightTriesAndEveryRefusalIsFinal() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root)
    for status in [401,403,404,413,429,503] {
      let record = LeafFake.record([("h", nil)])
      try await archive.save(record, thumbnails: [])
      let response = FakeLink.Turn.plain(status, "{}")
      let link = FakeLink(member, [response] + Array(repeating: [staff, response], count: 10).flatMap { $0 })
      await deliver(archive, link, saved: record.id, confirmed: true)
      for _ in 0..<10 { await deliver(archive, link) }
      let pending = try await archive.reports(for: "scope")
      XCTAssertTrue(pending.isEmpty)
      XCTAssertEqual(link.sent.filter { $0.httpMethod == "POST" }.count, status == 503 ? 8 : 1)
      XCTAssertEqual(link.renewals, 0)
    }
  }

  func testReportSkipsOversizeDeletedAndRevoked() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = LeafArchive(root: root)
    var large = LeafFake.record([("s", 1)])
    large.metrics.version = String(repeating: "a", count: 256 * 1024)
    try await archive.save(large, thumbnails: [])
    let link = FakeLink(member, [.plain(200, #"{"available":true,"roles":[{"role":"moderator"}]}"#)])
    await deliver(archive, link, saved: large.id, confirmed: true)
    for delete in [true, false] {
      let record = LeafFake.record([("s", 1)])
      try await archive.save(record, thumbnails: [])
      _ = try await archive.enqueue(record.id, owner: "scope")
      if delete { try await archive.delete(record.id) }
      await deliver(archive, link)
    }
    XCTAssertEqual(link.sent.map { $0.url?.path }, ["/api/community/admin/me"])
    let pending = try await archive.reports(for: "scope")
    XCTAssertTrue(pending.isEmpty)
  }

  func testRowsFillInAndTheRecordComesWithDone() async throws {
    let link = FakeLink(.guest, [.lines(whole)])
    let upload = upload(link)
    var seen = [Int](), checking = [Bool]()
    let record = try await upload.confirm(checking: { checking.append($0) }) {
      seen.append(upload.answers.compactMap { $0 }.count)
    }
    XCTAssertEqual(checking, [true, false])
    XCTAssertEqual(seen, [1, 2])
    XCTAssertEqual(record.rows.map(\.certain), [true, true])
    XCTAssertEqual(record.metrics.frontierStatus, "not_needed")
    XCTAssertNil(link.sent[0].value(forHTTPHeaderField: "Authorization"))
    XCTAssertEqual(link.sent[0].value(forHTTPHeaderField: "Accept"), "application/x-ndjson")
    XCTAssertTrue(link.waits.isEmpty)
  }

  func testLaterAnswerReplacesUnknownEventsPassAndUnreadableRowIsNoAnswer() async throws {
    let link = FakeLink(.guest, [.lines([
      Self.leaf(0, "pests", 0.6), #"{"event":"news","index":"x9"}"#.replacingOccurrences(of: #""x9""#, with: "9"),
      #"{"event":"leaf","index":1,"result":{"confidence":"wrong"}}"#, Self.leaf(0, "healthy"),
      #"{"event":"done"}"#])])
    let record = try await upload(link).confirm {}
    XCTAssertEqual(record.results[0].class_name, "healthy")
    XCTAssertNil(record.rows[1].answer)
  }

  func testCutStreamKeepsItsRowsAndGoesAgainWithTheSameId() async throws {
    let link = FakeLink(.guest, [.cut([whole[0], whole[1]]), .lines([whole[0]]), .fail(URLError(.timedOut)),
                                 .lines([whole[0], #"{"event":"error","detail":"busy","retry":true}"#]),
                                 .lines(whole)])
    let upload = upload(link)
    var least = 2
    link.slept = { least = min(least, upload.answers.compactMap { $0 }.count) }
    _ = try await upload.confirm {}
    XCTAssertEqual(least, 1)
    XCTAssertEqual(link.waits, [1, 2, 4, 8])
    XCTAssertEqual(Set(link.sent.map { $0.value(forHTTPHeaderField: "X-Idempotency-Key") }).count, 1)
  }

  func testDroppedConnectionAfterDoneIsAnAnswer() async throws {
    let record = try await upload(FakeLink(.guest, [.cut(whole)])).confirm {}
    XCTAssertEqual(record.summary.checked, 2)
  }

  func testRetriesStopAfterFourWaitsAndTheSamePassGoesAgain() async throws {
    let link = FakeLink(.guest, [])
    let upload = upload(link)
    let first = await trouble(upload)
    XCTAssertTrue(isLost(first))
    XCTAssertEqual(link.sent.count, 5)
    link.turns = [.lines(whole)]
    let record = try await upload.confirm {}
    XCTAssertEqual(record.id.uuidString, link.sent[0].value(forHTTPHeaderField: "X-Idempotency-Key"))
  }

  func testServerErrorsWaitAsLongAsTheServerSaysUpToThirtySeconds() async throws {
    let link = FakeLink(.guest, [
      .plain(503, "{}", ["Retry-After": "5"]), .plain(429, "{}", ["Retry-After": "3600"]),
      .plain(500, "oops"), .plain(504, "", ["Retry-After": "soon"]), .lines(whole)])
    _ = try await upload(link).confirm {}
    XCTAssertEqual(link.waits, [5, 30, 4, 8])
  }

  func testFinalRefusalsAreNotRepeated() async {
    for status in [400, 401, 403, 404, 409, 413, 422, 429, 501] {
      let link = FakeLink(.guest, [.plain(status, #"{"detail":"no"}"#)])
      let result = await trouble(upload(link))
      XCTAssertNotNil(refusal(result), "\(status)")
      XCTAssertEqual(link.sent.count, 1)
    }
    for body in [#"{"available":true,"results":[]}"#, "text"] {
      let result = await trouble(upload(FakeLink(.guest, [.plain(200, body)])))
      XCTAssertNotNil(refusal(result), body)
    }
    let ended = [#"{"event":"error","detail":"no","retry":false}"#, "text", #"{"event":"leaf","index":7}"#]
    for line in ended {
      let result = await trouble(upload(FakeLink(.guest, [.lines([line])])))
      XCTAssertNotNil(refusal(result), line)
    }
  }

  /// The server says so before it reads the photos, while its models are being replaced.
  func testAServerThatCannotCheckNowGetsTheSamePassAgain() async throws {
    let away = FakeLink.Turn.plain(200, #"{"available":false}"#)
    let link = FakeLink(.guest, Array(repeating: away, count: 5) + [.lines(whole)])
    let upload = upload(link)
    guard case .busy? = await trouble(upload) else { return XCTFail("Not a passing trouble") }
    XCTAssertEqual(link.waits, [1, 2, 4, 8])
    _ = try await upload.confirm {}
    XCTAssertEqual(Set(link.sent.map { $0.value(forHTTPHeaderField: "X-Idempotency-Key") }).count, 1)
  }

  func testPlainAnswerIsStillRead() async throws {
    let body = #"{"available":true,"results":[\#(Self.json(LeafFake.answer())),\#(Self.json(LeafFake.answer("healthy")))]}"#
    let record = try await upload(FakeLink(.guest, [.plain(200, body)])).confirm {}
    XCTAssertEqual(record.summary.main?.certain, true)
  }

  func testGuestOutOfScansSendsTheSamePassAfterSigningIn() async throws {
    let link = FakeLink(.guest, [.plain(429, "{}", quota), .lines(whole)])
    let upload = upload(link)
    guard case .denied(let denial)? = await trouble(upload) else { return XCTFail("Not a limit") }
    XCTAssertTrue(denial.guest)
    XCTAssertEqual(denial.feature, .live)
    link.account = member
    _ = try await upload.confirm {}
    XCTAssertEqual(link.sent.map { $0.value(forHTTPHeaderField: "Authorization") }, [nil, "Bearer token-a"])
    XCTAssertEqual(link.sent[0].value(forHTTPHeaderField: "X-Idempotency-Key"),
                   link.sent[1].value(forHTTPHeaderField: "X-Idempotency-Key"))
  }

  func testASignInBetweenAttemptsDoesNotChargeASecondScan() async throws {
    let link = FakeLink(.guest, [.cut([whole[0]]), .lines(whole)])
    link.slept = { link.account = self.member }
    let upload = upload(link)
    _ = try await upload.confirm {}
    XCTAssertEqual(link.sent.map { $0.value(forHTTPHeaderField: "Authorization") }, [nil, nil])
  }

  func testAMembersPassNeverGoesOutWithoutTheMember() async throws {
    var link = FakeLink(.unavailable, [.lines(whole)])
    let offline = await trouble(upload(link, owner: "a"))
    XCTAssertTrue(isLost(offline))
    XCTAssertTrue(link.sent.isEmpty)
    for account in [AccountPhase.guest, .member(Self.profile("b"))] {
      link = FakeLink(account, [.lines(whole)])
      let gone = await trouble(upload(link, owner: "a"))
      XCTAssertTrue(refusal(gone) is LeafPayerGone)
      XCTAssertTrue(link.sent.isEmpty)
    }
  }

  /// A stored sign-in may be a member's. Sent without its token, the pass would use up the scan
  /// of the guests at this address.
  func testAPassWaitsForAStoredSignInThatCannotBeCheckedYet() async throws {
    let link = FakeLink(.unavailable, [.lines(whole)])
    let upload = upload(link)
    let offline = await trouble(upload)
    XCTAssertTrue(isLost(offline))
    XCTAssertEqual(link.waits, [1, 2, 4, 8])
    XCTAssertTrue(link.sent.isEmpty)
    link.account = member
    _ = try await upload.confirm {}
    XCTAssertEqual(link.sent.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer token-a"])
    let ended = FakeLink(.restoring, [.lines(whole)])
    ended.slept = { ended.account = .guest }
    _ = try await self.upload(ended).confirm {}
    XCTAssertEqual(ended.sent.map { $0.value(forHTTPHeaderField: "Authorization") }, [nil])
  }

  /// Nobody was turned away, so the live scan stays on the Scan tab.
  func testAPayerWhoSignedOutIsNoRefusalByTheServer() async throws {
    let link = FakeLink(member, [.fail(URLError(.timedOut)), .lines(whole)])
    link.slept = { link.account = .guest }
    let gone = await trouble(upload(link))
    let error = try XCTUnwrap(refusal(gone))
    XCTAssertEqual(link.sent.count, 1)
    XCTAssertFalse(LeafAccess.refused(error, owner: nil, account: link.account))
    // The token ended first, and the server was the one to notice.
    let late = FakeLink(member, [.plain(401, "{}"), .lines(whole)])
    late.renewed = { late.account = .guest }
    let ended = await trouble(upload(late))
    XCTAssertTrue(refusal(ended) is LeafPayerGone)
    XCTAssertEqual(late.sent.count, 1)
  }

  func testAnExpiredTokenIsRenewedOnce() async throws {
    var link = FakeLink(member, [.plain(401, "{}"), .lines(whole)])
    _ = try await upload(link, owner: "a").confirm {}
    XCTAssertEqual(link.sent.last?.value(forHTTPHeaderField: "Authorization"), "Bearer token-a-new")
    link = FakeLink(member, [.plain(401, "{}"), .plain(401, "{}")])
    let result = await trouble(upload(link, owner: "a"))
    XCTAssertNotNil(refusal(result))
    XCTAssertEqual(link.renewals, 1)
    // Only a settled account can be told that the live scan is not for it.
    link = FakeLink(.guest, [.cut([]), .plain(403, "{}"), .lines(whole)])
    link.slept = { link.account = .restoring }
    _ = try await upload(link).confirm {}
    XCTAssertEqual(link.waits, [1, 2])
  }

  func testSpeciesFollowsTheLeavesWithTheSamePayer() async throws {
    let link = FakeLink(member, [])
    let upload = upload(link, owner: "a")
    let early = try await upload.identify(locale: "en")
    XCTAssertNil(early)
    link.turns = [.lines(whole), .plain(200, #"{"available":true,"results":[{"scientific_name":"Ficus"}]}"#)]
    _ = try await upload.confirm {}
    let species = try await upload.identify(locale: "en")
    XCTAssertEqual(species?.results?.first?.scientific_name, "Ficus")
    XCTAssertEqual(link.sent.last?.url?.path, "/api/live/identify")
    XCTAssertEqual(link.sent.last?.value(forHTTPHeaderField: "Authorization"), "Bearer token-a")
  }

  func testThePlantLookupGoesAgainWithTheSameIdAndGivesUpEarly() async throws {
    let named = FakeLink.Turn.plain(200, #"{"available":true,"results":[{"scientific_name":"Ficus"}]}"#)
    let busy = FakeLink.Turn.plain(503, "{}", ["Retry-After": "3"])
    let cut = FakeLink.Turn.fail(URLError(.networkConnectionLost)), late = FakeLink.Turn.fail(URLError(.timedOut))
    let passing: [(turns: [FakeLink.Turn], waits: [Int])] = [([busy], [3]), ([cut], [1]), ([late, cut], [1, 2])]
    for (turns, waits) in passing {
      let link = FakeLink(.guest, [.lines(whole)])
      link.turns += turns
      link.turns.append(named)
      let upload = upload(link)
      _ = try await upload.confirm {}
      let species = try await upload.identify(locale: "en")
      XCTAssertEqual(species?.results?.first?.scientific_name, "Ficus")
      XCTAssertEqual(link.waits, waits)
      XCTAssertEqual(link.sent.count, turns.count + 2)
      XCTAssertEqual(Set(link.sent.map { $0.value(forHTTPHeaderField: "X-Idempotency-Key") }).count, 1)
    }
    let used = FakeLink.Turn.plain(409, "{}")
    let ends: [(turns: [FakeLink.Turn], tries: Int)] = [([busy, busy, busy, named], 3), ([used, named], 1)]
    for (turns, tries) in ends {
      let link = FakeLink(.guest, [.lines(whole)])
      link.turns += turns
      let upload = upload(link)
      _ = try await upload.confirm {}
      do {
        _ = try await upload.identify(locale: "en")
        XCTFail("Named")
      } catch { XCTAssertTrue(error is LeafTrouble) }
      XCTAssertEqual(link.sent.count, tries + 1)
    }
  }

  func testClosingAsksWhileThePassCanStillGiveAnAnswer() throws {
    func denial(guest: Bool) throws -> LeafTrouble {
      let read = MeteredDenial.read(
        status: 429, header: { self.quota[$0] }, url: URL(string: "https://x/api/live/confirm"), guest: guest)
      return .denied(try XCTUnwrap(read))
    }
    func asks(_ trouble: LeafTrouble?, signedIn: Bool = false) -> Bool {
      LeafTrouble.asksBeforeClosing(trouble, signedIn: signedIn)
    }
    let open: [LeafTrouble?] = [nil, .lost, .busy(after: nil), .busy(after: 9)]
    for trouble in open { XCTAssertTrue(asks(trouble)) }
    let guest = try denial(guest: true), member = try denial(guest: false)
    XCTAssertFalse(asks(guest))
    XCTAssertTrue(asks(guest, signedIn: true))
    XCTAssertFalse(asks(member, signedIn: true))
    XCTAssertFalse(asks(.refused(APIError.server(409))))
    XCTAssertFalse(asks(.refused(LeafPayerGone()), signedIn: true))
  }

  func testEveryTroubleHasAnAndroidTextAndOnlyPassingOnesRepeat() throws {
    let denial = try XCTUnwrap(MeteredDenial.read(
      status: 429, header: { self.quota[$0] }, url: URL(string: "https://x/api/live/confirm"), guest: true))
    let all: [LeafTrouble] = [
      .lost, .busy(after: nil), .busy(after: 9), .denied(denial), .refused(APIError.server(409)),
      .refused(APIError.quota), .refused(APIError.invalid)]
    XCTAssertEqual(all.map { $0.pause(2) }, [2, 2, 9, nil, nil, nil, nil])
    var names = Set<String>()
    for trouble in all {
      for accepted in [false, true] {
        let text = trouble.text(accepted: accepted)
        names.formUnion([text.title, text.body])
      }
    }
    XCTAssertEqual(names.count, 14)
    let known = try GeneratedResources.strings()
    for name in names {
      XCTAssertNotNil(known.en.strings[name], name)
      XCTAssertNotNil(known.ru.strings[name], name)
    }
  }

  func testCancellationStopsTheRetries() async {
    let link = FakeLink(.guest, [])
    let upload = upload(link)
    let task = Task { try await upload.confirm {} }
    link.slept = { task.cancel() }
    do {
      _ = try await task.value
      XCTFail("Answered")
    } catch { XCTAssertTrue(error is CancellationError) }
    XCTAssertEqual(link.sent.count, 1)
  }

  func testLinesAreCutAtTheLineFeedAndHaveALimit() throws {
    var lines = LeafLines()
    var out = [String]()
    for byte in Data("{\"a\":1}\n\n{\"b\":2}".utf8) {
      if let line = try lines.add(byte) { out.append(String(decoding: line, as: UTF8.self)) }
    }
    XCTAssertEqual(out, ["{\"a\":1}", ""])
    lines = LeafLines()
    XCTAssertThrowsError(try (0...LeafLines.limit).forEach { _ in _ = try lines.add(1) })
  }
}
