import XCTest

@testable import PlantCore

/// Time that moves only when a test says so. `run` lets every task work until it waits.
@MainActor
final class VirtualClock {
  private(set) var now = 0
  private var sleepers = [UUID: (due: Int, wake: CheckedContinuation<Void, Error>)]()

  func sleep(_ milliseconds: Int) async throws {
    let id = UUID()
    let due = now + milliseconds
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { sleepers[id] = (due, $0) }
    } onCancel: {
      Task { @MainActor in self.sleepers.removeValue(forKey: id)?.wake.resume(throwing: CancellationError()) }
    }
  }

  func run() async {
    for _ in 0..<200 { await Task.yield() }
  }

  /// Moves on by `milliseconds`, stopping at every sleeper on the way.
  func advance(_ milliseconds: Int) async {
    let end = now + milliseconds
    await run()
    while let next = sleepers.min(by: { $0.value.due < $1.value.due }), next.value.due <= end {
      now = next.value.due
      sleepers.removeValue(forKey: next.key)?.wake.resume()
      await run()
    }
    now = end
  }
}

/// A door that a scripted answer waits at.
@MainActor
final class Door {
  private var open = false
  private var waiting = [CheckedContinuation<Void, Never>]()

  func wait() async {
    if !open { await withCheckedContinuation { waiting.append($0) } }
  }

  func unlock() {
    open = true
    waiting.forEach { $0.resume() }
    waiting = []
  }
}

/// One sent pass from its first upload to the saved scan, on virtual time: Android's
/// `LiveResultSessionTest` and `LiveSessionHolderTest`.
@MainActor
final class LiveSessionTests: XCTestCase {
  private let pests = liveAnswer("pests")
  private let healthy = liveAnswer("healthy")
  private let clock = VirtualClock()
  private lazy var uploads = Uploads(clock)
  private lazy var store = LiveScanStore(root: scratchFolder(self)) { [self] in plants.contains($0) }
  private var plants = Set<UUID>()

  /// Answers from a script, and records who asked for what and when.
  @MainActor
  private final class Uploads: LiveUploads {
    typealias Script = (_ update: (LiveUpdate) -> Void) async throws -> LiveConfirmation
    let online = LiveValue(true)
    let identity = LiveValue(LiveIdentity())
    var sentBy = [String?]()
    var identifiedBy = [String?]()
    var passes = [UUID]()
    var photos = [[Data]]()
    var times = [Int]()
    var species: () async throws -> SpeciesIdentification = {
      SpeciesIdentification(
        available: true, results: [.init(scientific_name: "Ficus elastica", score: 0.9)])
    }
    var answer: Script = { _ in throw LiveFailure.temporary(after: nil, cause: nil) }
    private let clock: VirtualClock

    init(_ clock: VirtualClock) {
      self.clock = clock
      signIn("owner")
    }

    func signIn(_ actor: String) {
      identity.value.update(
        .member(AccountProfile(nickname: "Fern", community_actor_id: actor)))
    }

    func confirm(
      _ frames: [Data], pass: UUID, payer: String?, update: (LiveUpdate) -> Void
    ) async throws -> LiveConfirmation {
      sentBy.append(payer)
      passes.append(pass)
      photos.append(frames)
      times.append(clock.now)
      return try await answer(update)
    }

    func identify(_ photo: Data, pass: UUID, locale: String, payer: String?) async throws
      -> SpeciesIdentification
    {
      identifiedBy.append(payer)
      passes.append(pass)
      return try await species()
    }
  }

  private func temporary(_ after: Int? = nil) -> LiveFailure { .temporary(after: after, cause: nil) }

  private func quota(guest: Bool) -> LiveFailure {
    .denied(
      MeteredDenial(
        status: 429, plan: guest ? "guest" : "free", limit: 1, remaining: 0,
        resetAt: "2026-12-24T00:00:00Z", feature: .liveScan, guest: guest))
  }

  private var both: LiveConfirmation { LiveConfirmation(available: true, results: [pests, healthy]) }

  private func review(_ leaves: [Int] = [1, 2]) -> LiveReview {
    LiveReview(
      frames: leaves.map {
        LiveFrame(
          leaf: $0, box: resultBox, jpeg: Data([UInt8($0)]),
          confirm: { $0.canConfirmLeaf(resultBox) })
      }, overview: Data([9]))
  }

  /// A pass over two leaves, 1 and 2, with a wide photo.
  private func open(owner: String? = "owner", plant: UUID? = nil) -> LiveSession {
    let session = LiveSession(
      review(), owner: owner, plant: plant, clock: { Date(timeIntervalSince1970: 1000) },
      sleep: clock.sleep)
    addTeardownBlock { @MainActor in session.close() }
    return session
  }

  private func start(_ session: LiveSession) async {
    session.start(uploads: uploads, store: store, locale: "en")
    await clock.run()
  }

  /// Waits for real file work, which virtual time does not cover.
  private func saved(_ session: LiveSession) async {
    for _ in 0..<400 where session.saved == .none {
      await clock.run()
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    await clock.run()
  }

  private func classes(_ session: LiveSession) -> [String?] {
    session.data.rows.map { $0.answer?.class_name }
  }

  func testTheSpeciesIsAskedOnlyOnceTheServerHasTakenThePass() async {
    let accepted = Door()
    let done = Door()
    uploads.answer = { [both] update in
      await accepted.wait()
      update(.accepted)
      await done.wait()
      return both
    }
    let session = open()
    await start(session)
    XCTAssertTrue(uploads.identifiedBy.isEmpty)

    accepted.unlock()
    await clock.run()
    XCTAssertEqual(uploads.identifiedBy, ["owner"])
    XCTAssertEqual(session.data.species, LiveSpecies(scientific: "Ficus elastica"))
    XCTAssertEqual(session.stage, .checking)

    done.unlock()
    await saved(session)
    XCTAssertEqual(uploads.identifiedBy.count, 1)
    XCTAssertEqual(Set(uploads.passes), [session.review.pass])
    XCTAssertEqual(store.card(session.review.pass)?.species?.scientific, "Ficus elastica")
    XCTAssertEqual(session.stage, .done)
  }

  func testARefusedOrLostCheckIsNeverFollowedByAnIdentification() async {
    uploads.answer = { _ in throw LiveFailure.final(APIError.server(409)) }
    let refused = open()
    await start(refused)
    XCTAssertEqual(refused.stage, .done)
    XCTAssertTrue(refused.failed)
    XCTAssertEqual(uploads.sentBy.count, 1)

    uploads.answer = { [self] _ in throw temporary() }
    let lost = open()
    await start(lost)
    await clock.advance(60_000)
    XCTAssertEqual(lost.stage, .checking)
    XCTAssertEqual(lost.resending, .offered)
    XCTAssertTrue(uploads.identifiedBy.isEmpty)
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testATemporaryFailureIsRepeatedWithTheSamePassAndGrowingWaits() async {
    let session = open()
    await start(session)
    await clock.advance(60_000)
    XCTAssertEqual(uploads.times, [0, 1_000, 3_000, 7_000, 15_000])
    XCTAssertEqual(Set(uploads.passes), [session.review.pass])
    XCTAssertEqual(Set(uploads.photos), [[Data([1]), Data([2])]])
    XCTAssertFalse(session.failed)
    XCTAssertTrue(session.data.rows.allSatisfy(\.waiting))
  }

  func testTheServersOwnWaitComesFirst() async {
    uploads.answer = { [self] _ in
      if uploads.times.count == 1 { throw temporary(3_000) }
      return both
    }
    let session = open()
    await start(session)
    await clock.advance(2_999)
    XCTAssertEqual(uploads.times, [0])
    await clock.advance(1)
    XCTAssertEqual(uploads.times, [0, 3_000])
    await saved(session)
    XCTAssertEqual(session.saved, .saved)
  }

  func testTheUserCanSendAPassAgainAfterTheRetriesRanOut() async {
    let session = open()
    await start(session)
    await clock.advance(60_000)
    uploads.answer = { [both] _ in both }
    await clock.advance(600_000)
    XCTAssertEqual(uploads.times.count, 5)

    session.resend()
    session.resend()
    await saved(session)
    XCTAssertEqual(uploads.times.count, 6)
    XCTAssertEqual(Set(uploads.passes), [session.review.pass])
    XCTAssertEqual(session.resending, .none)
    XCTAssertNil(session.failure)
    XCTAssertEqual(store.cards.count, 1)
  }

  func testAPassSendsItselfWhenTheNetworkComesBack() async {
    uploads.online.value = false
    let session = open()
    await start(session)
    await clock.advance(60_000)
    XCTAssertEqual(session.resending, .waitingForNetwork)
    XCTAssertEqual(uploads.times.count, 5)

    uploads.answer = { [both] _ in both }
    uploads.online.value = true
    await saved(session)
    XCTAssertEqual(uploads.times.count, 6)
    XCTAssertEqual(session.saved, .saved)
  }

  func testAServerErrorOnAGoodNetworkWaitsForTheUser() async {
    let session = open()
    await start(session)
    await clock.advance(60_000)
    XCTAssertEqual(session.resending, .offered)
    uploads.online.value = false
    await clock.run()
    XCTAssertEqual(session.resending, .waitingForNetwork)
    XCTAssertEqual(uploads.times.count, 5)
    uploads.online.value = true
    await clock.run()
    XCTAssertEqual(uploads.times.count, 6)
  }

  func testClosingThePageDropsAPassThatWaits() async {
    uploads.online.value = false
    let session = open()
    await start(session)
    await clock.advance(60_000)
    session.close()
    uploads.online.value = true
    session.resend()
    await clock.advance(60_000)
    XCTAssertEqual(uploads.times.count, 5)
    XCTAssertEqual(session.stage, .closed)
    XCTAssertTrue(session.data.leaves.isEmpty)
    XCTAssertEqual(session.resending, .none)
    XCTAssertNil(session.overview)
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testLeavesAppearAsTheyAreAnsweredAndTheVerdictOnlyAtTheEnd() async {
    let steps = (0..<3).map { _ in Door() }
    let second = liveAnswer("pests", 0.93, family: "frontier")
    uploads.answer = { [healthy] update in
      update(.accepted)
      update(.leaf(index: 1, healthy))
      await steps[0].wait()
      update(.leaf(index: 0, healthy))
      await steps[1].wait()
      update(.leaf(index: 0, second))
      await steps[2].wait()
      return LiveConfirmation(available: true, results: [second, healthy])
    }
    let session = open()
    var changes = 0
    session.onChange = { changes += 1 }
    await start(session)
    XCTAssertEqual(classes(session), [nil, "healthy"])
    XCTAssertEqual(session.data.rows.map(\.waiting), [true, false])
    XCTAssertEqual(session.data.answered, 1)

    var before = changes
    steps[0].unlock()
    await clock.run()
    XCTAssertGreaterThan(changes, before)
    XCTAssertEqual(classes(session), ["healthy", "healthy"])
    XCTAssertEqual(session.data.answered, 2)
    XCTAssertFalse(session.data.complete)

    before = changes
    steps[1].unlock()
    await clock.run()
    XCTAssertGreaterThan(changes, before)
    XCTAssertEqual(classes(session), ["pests", "healthy"])
    XCTAssertFalse(session.data.complete)
    XCTAssertEqual(session.saved, .none)

    steps[2].unlock()
    await saved(session)
    XCTAssertTrue(session.data.complete)
    XCTAssertEqual(json(session.data.combined.main), json(second))
  }

  func testACheckThatEndsHalfwayKeepsItsLeavesAndIsNotSaved() async {
    uploads.answer = { [pests] update in
      update(.accepted)
      update(.leaf(index: 0, pests))
      throw LiveFailure.final(APIError.server(409))
    }
    let session = open()
    await start(session)
    XCTAssertEqual(session.stage, .done)
    XCTAssertTrue(session.failed)
    XCTAssertEqual(classes(session), ["pests", nil])
    XCTAssertEqual(session.data.rows.last?.reason, .missing)
    XCTAssertFalse(session.data.complete)
    XCTAssertEqual(session.saved, .none)
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testAGuestOutOfScansCanSignInAndSendTheSamePass() async {
    uploads.identity.value.update(.guest)
    uploads.answer = { [self] _ in throw quota(guest: true) }
    let session = open(owner: nil)
    await start(session)
    XCTAssertEqual(session.stage, .done)
    XCTAssertTrue(session.failed)
    XCTAssertEqual(session.denial?.feature, .liveScan)
    XCTAssertEqual(session.resending, .none)
    XCTAssertFalse(session.data.rows.contains(where: \.waiting))
    session.limitShown = true

    let done = Door()
    uploads.answer = { [both] _ in
      await done.wait()
      return both
    }
    uploads.signIn("signed-in")
    await clock.run()
    // Signing in alone spends nothing of the new account.
    XCTAssertEqual(session.resending, .offered)
    XCTAssertEqual(uploads.sentBy, [nil])
    XCTAssertFalse(session.data.rows.contains(where: \.waiting))

    session.resend()
    await clock.run()
    XCTAssertEqual(session.stage, .checking)
    XCTAssertTrue(session.data.rows.allSatisfy(\.waiting))
    XCTAssertFalse(session.limitShown)
    done.unlock()
    await saved(session)
    XCTAssertEqual(uploads.sentBy, [nil, "signed-in"])
    XCTAssertEqual(Set(uploads.passes), [session.review.pass])
    XCTAssertFalse(session.failed)
    XCTAssertNil(session.denial)
    XCTAssertEqual(session.saved, .saved)
  }

  func testAPassSentAgainAfterASignInDoesNotWaitForTheNetwork() async {
    uploads.identity.value.update(.guest)
    uploads.answer = { [self] _ in throw quota(guest: true) }
    let session = open(owner: nil)
    await start(session)
    uploads.signIn("signed-in")
    await clock.run()
    uploads.online.value = false
    await clock.run()
    uploads.online.value = true
    await clock.run()
    XCTAssertEqual(session.resending, .offered)
    XCTAssertEqual(uploads.sentBy, [nil])
  }

  func testARetryNeverMovesThePassToAnotherPayer() async {
    uploads.identity.value.update(.guest)
    uploads.answer = { [self] update in
      update(.accepted)
      throw temporary()
    }
    let session = open(owner: nil)
    await start(session)
    uploads.signIn("signed-in")
    await clock.advance(60_000)
    XCTAssertEqual(uploads.sentBy.count, 5)
    XCTAssertEqual(Set(uploads.sentBy), [nil])
    XCTAssertEqual(uploads.identifiedBy, [nil])
  }

  func testAnAccountOutOfScansIsAFinalAnswer() async {
    uploads.answer = { [self] _ in throw quota(guest: false) }
    let session = open()
    await start(session)
    await clock.advance(60_000)
    XCTAssertEqual(session.stage, .done)
    XCTAssertEqual(session.denial?.guest, false)
    XCTAssertEqual(session.resending, .none)
    XCTAssertEqual(uploads.sentBy.count, 1)
    XCTAssertTrue(uploads.identifiedBy.isEmpty)
  }

  func testAFailedIdentificationDoesNotTouchTheLeaves() async {
    uploads.species = { [self] in throw temporary() }
    uploads.answer = { [both] update in
      update(.accepted)
      return both
    }
    let session = open()
    await start(session)
    await saved(session)
    XCTAssertEqual(session.stage, .identifying)
    XCTAssertTrue(session.data.complete)
    await clock.advance(10_000)
    XCTAssertEqual(session.stage, .done)
    XCTAssertEqual(uploads.identifiedBy.count, 3)
    XCTAssertFalse(session.failed)
    XCTAssertNil(session.denial)
    XCTAssertNil(session.data.species)
    XCTAssertEqual(session.saved, .saved)
  }

  func testAFinishedCheckIsSavedBeforeItsSpeciesIsKnown() async {
    uploads.species = { [clock] in
      try await clock.sleep(1_000_000)
      throw APIError.invalid
    }
    uploads.answer = { [both] update in
      update(.accepted)
      return both
    }
    let session = open()
    await start(session)
    await saved(session)
    XCTAssertEqual(session.saved, .saved)
    XCTAssertEqual(session.stage, .identifying)
    // Leaving now loses the name and not the scan.
    session.close()
    await clock.run()
    XCTAssertEqual(store.card(session.review.pass)?.classKey, "pests")
    XCTAssertNil(store.card(session.review.pass)?.species)
    XCTAssertEqual(session.stage, .closed)
  }

  func testASpeciesThatArrivesLateIsAddedToTheSavedScan() async {
    let named = Door()
    uploads.species = {
      await named.wait()
      return SpeciesIdentification(
        available: true,
        results: [
          .init(scientific_name: "Ficus elastica", score: 0.2),
          .init(
            scientific_name: "Ficus lyrata", common_names: ["Fiddle-leaf fig"], score: 0.9),
        ])
    }
    uploads.answer = { [both] update in
      update(.accepted)
      return both
    }
    let session = open()
    await start(session)
    await saved(session)
    XCTAssertNil(session.data.species)
    XCTAssertNil(store.card(session.review.pass)?.species)
    named.unlock()
    await clock.run()
    XCTAssertEqual(session.stage, .done)
    let species = LiveSpecies(scientific: "Ficus lyrata", common: "Fiddle-leaf fig")
    XCTAssertEqual(store.card(session.review.pass)?.species, species)
    XCTAssertEqual(session.data.species, species)
  }

  func testThePageStopsLookingForASlowSpecies() async {
    uploads.species = { [clock] in
      try await clock.sleep(1_000_000)
      throw APIError.invalid
    }
    uploads.answer = { [both] update in
      update(.accepted)
      return both
    }
    let session = open()
    await start(session)
    await saved(session)
    await clock.advance(29_999)
    XCTAssertEqual(session.stage, .identifying)
    await clock.advance(1)
    XCTAssertEqual(session.stage, .done)
    XCTAssertEqual(session.saved, .saved)
  }

  func testTheScanKeepsItsPlantAndTheTimeItWasSaved() async {
    let plant = UUID()
    plants = [plant]
    uploads.answer = { [both] _ in both }
    let session = open(plant: plant)
    session.start(uploads: uploads, store: store, locale: "en") { outcome in
      Data((outcome.confirmed[1] ?? "none").utf8)
    }
    await saved(session)
    let card = store.card(session.review.pass)
    XCTAssertEqual(card?.plant, plant)
    XCTAssertEqual(session.savedAt, Date(timeIntervalSince1970: 1000))
    XCTAssertEqual(card?.date, session.savedAt)
    XCTAssertEqual(try Data(contentsOf: store.leafPhoto(session.review.pass, 1)), Data([2]))
    XCTAssertEqual(try Data(contentsOf: store.overviewPhoto(session.review.pass)), Data([9]))
    XCTAssertEqual(try Data(contentsOf: store.report(session.review.pass)), Data("pests".utf8))
  }

  func testAPassOfASignedOutAccountIsNotSaved() async {
    uploads.answer = { [both] _ in both }
    uploads.signIn("someone-else")
    let session = open()
    await start(session)
    await clock.run()
    XCTAssertEqual(session.stage, .done)
    XCTAssertEqual(session.saved, .none)
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testAPassThatCannotBeWrittenSaysSo() async throws {
    let taken = scratchFolder(self)
    try Data([1]).write(to: taken)
    let broken = LiveScanStore(root: taken) { _ in true }
    uploads.answer = { [both] _ in both }
    let session = open()
    session.start(uploads: uploads, store: broken, locale: "en")
    await saved(session)
    XCTAssertEqual(session.saved, .failed)
    XCTAssertNil(session.savedAt)
    XCTAssertTrue(session.data.complete)
  }

  func testOnlyACheckWithAnAnswerIsSaved() async {
    var away = pests
    away.available = false
    uploads.answer = { _ in LiveConfirmation(available: true, results: [away, away]) }
    let session = open()
    await start(session)
    await clock.run()
    XCTAssertEqual(session.stage, .done)
    XCTAssertTrue(session.data.complete)
    XCTAssertEqual(session.saved, .none)
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testADisabledServerFailsThePassForGood() async {
    uploads.answer = { _ in LiveConfirmation(available: false) }
    let session = open()
    await start(session)
    XCTAssertEqual(session.stage, .done)
    XCTAssertTrue(session.failed)
    XCTAssertNil(session.failure)
    XCTAssertEqual(uploads.sentBy.count, 1)
  }

  func testOnlyANamedMatchIsASpecies() {
    func species(_ matches: [SpeciesIdentification.Match]) -> LiveSpecies? {
      LiveSession.species(SpeciesIdentification(available: true, results: matches))
    }
    XCTAssertNil(species([]))
    XCTAssertNil(species([.init(scientific_name: " ", score: 0.9)]))
    XCTAssertNil(species([.init(scientific_name: "Ficus", score: 0)]))
    XCTAssertNil(species([.init(scientific_name: "Ficus", score: 1.1)]))
    XCTAssertNil(species([.init(common_names: ["Fig"], score: 0.9)]))
    XCTAssertEqual(
      species([.init(scientific_name: "Ficus", common_names: [" "], score: 1)]),
      LiveSpecies(scientific: "Ficus"))
  }

  // MARK: The holder

  func testTheHolderKeepsOnePassAndForgetsAnUnopenedOne() async {
    let holder = LiveSessionHolder(sleep: clock.sleep)
    let old = open()
    let next = open()
    holder.publish(old)
    XCTAssertNil(holder.find(nil))
    XCTAssertNil(holder.find(UUID()))
    XCTAssertEqual(old.overview, Data([9]))
    XCTAssertTrue(old.data.rows.allSatisfy(\.waiting))
    XCTAssertEqual(old.stage, .sending)
    // The same pass published again stays as it is.
    holder.publish(LiveSession(old.review, owner: "owner", sleep: clock.sleep))
    XCTAssertTrue(holder.find(old.review.pass) === old)

    holder.publish(next)
    XCTAssertEqual(old.stage, .closed)
    XCTAssertNil(old.overview)
    XCTAssertTrue(old.review.frames.isEmpty)
    XCTAssertNil(holder.find(old.review.pass))
    // A stale page cannot close the pass that follows.
    holder.close(old)
    XCTAssertTrue(holder.find(next.review.pass) === next)

    // The photos of a page that never opened do not stay in memory.
    await clock.advance(29_999)
    XCTAssertTrue(holder.find(next.review.pass) === next)
    await clock.advance(1)
    XCTAssertNil(holder.find(next.review.pass))
    XCTAssertEqual(next.stage, .closed)
    next.start(uploads: uploads, store: store, locale: "en")
    await clock.run()
    XCTAssertTrue(uploads.sentBy.isEmpty)
  }

  func testAnOpenedPassStaysWithTheHolder() async {
    let holder = LiveSessionHolder(sleep: clock.sleep)
    let session = open()
    holder.publish(session)
    await start(session)
    await clock.advance(60_000)
    XCTAssertTrue(holder.find(session.review.pass) === session)
    holder.close(session)
    XCTAssertEqual(session.stage, .closed)
    XCTAssertNil(holder.active)
  }
}
