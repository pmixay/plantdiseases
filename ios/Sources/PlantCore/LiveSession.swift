import Foundation

/// The check of one finished pass: it sends the photos, waits and sends them again when the
/// network or the server asks for it, looks the species up, and saves the result (Android's
/// `LiveResultSession`). It never holds a view, so it outlives the pages that show it.
@MainActor
final class LiveSession {
  /// In `identifying` the leaves are done and being saved, and only the species is missing.
  enum Stage: Equatable { case sending, checking, identifying, done, closed }

  /// Whether the finished check has reached the phone's own scan history.
  enum SaveState: Equatable { case none, saved, failed }

  /// What a pass that could not be sent is waiting for.
  enum Resend: Equatable {
    case none
    /// Only the user's "Send again" sends it.
    case offered
    /// "Send again" sends it, and so does the network when it comes back.
    case waitingForNetwork
  }

  /// Milliseconds before each repeated request.
  static let retryWaits = [1_000, 2_000, 4_000, 8_000]
  static let identifyRetries = 2
  /// How long the page looks for a species after the leaves are done.
  static let speciesWait = 30_000

  let review: LiveReview
  /// The member that ran the pass (`LiveIdentity.member`), or nil for a guest.
  let owner: String?
  /// The plant whose page started the scan. The saved scan is attached to it.
  let plant: UUID?

  private(set) var stage = Stage.sending { didSet { if stage != oldValue { onChange?() } } }
  private(set) var saved = SaveState.none { didSet { if saved != oldValue { onChange?() } } }
  private(set) var resending = Resend.none {
    didSet { if resending != oldValue { onChange?() } }
  }
  /// The leaves with their answers so far.
  private(set) var data: LiveResultData { didSet { onChange?() } }
  /// The screens' one listener. It is called after every change of the states above.
  var onChange: (() -> Void)?

  /// When the scan was saved. Set before `saved` says so.
  private(set) var savedAt: Date?
  /// The page has shown the limit dialog of `denial`. A sign-in resets it.
  var limitShown = false
  /// The page has said that the scan could not be saved.
  var saveErrorShown = false
  /// The wide photo of the plant.
  private(set) var overview: Data?
  /// The leaf check ended without an answer for every photo, or waits for a guest to sign in.
  private(set) var failed = false
  /// Why, when the server or the network said so.
  private(set) var failure: LiveFailure?
  /// The limit dialog's refusal (`LimitDialog.make`).
  var denial: MeteredDenial? { failure?.denial }
  private(set) var species: LiveSpecies?

  private let sleep: (_ milliseconds: Int) async throws -> Void
  private let clock: () -> Date
  /// Who pays for the pass. Fixed by the first request, so that no retry charges a second
  /// identity. The inner nil is a guest.
  private var payer: String??
  private var run: Task<Void, Never>?
  private var identification: Task<Void, Never>?
  private var identified = false
  private var sendAgain: CheckedContinuation<Void, Never>?

  init(
    _ review: LiveReview, owner: String?, plant: UUID? = nil,
    clock: @escaping () -> Date = Date.init,
    sleep: @escaping (_ milliseconds: Int) async throws -> Void = {
      try await Task.sleep(nanoseconds: UInt64($0) * 1_000_000)
    }
  ) {
    self.review = review
    self.owner = owner
    self.plant = plant
    self.clock = clock
    self.sleep = sleep
    overview = review.takePlant()
    if let owner { payer = .some(owner) }
    data = review.result(nil)
  }

  /// Sends the pass. `report` writes its image-free performance report from the server's answer,
  /// or nil without one. A second call does nothing.
  func start(
    uploads: LiveUploads, store: LiveScanStore, locale: String,
    report: @escaping (LiveReviewOutcome) -> Data? = { _ in nil }
  ) {
    guard stage == .sending else { return }
    let photos = review.begin().map(\.jpeg)
    stage = .checking
    run = Task {
      if !photos.isEmpty { merge(await check(uploads, photos, locale)) }
      if Task.isCancelled { return }
      if !failed { await finish(uploads, store, report) }
      if Task.isCancelled { return }
      identification?.cancel()
      stage = .done
    }
  }

  /// Sends the photos of a pass that waits in `resending` again. Costs no second scan.
  func resend() {
    sendAgain?.resume()
    sendAgain = nil
  }

  /// Closes the pass for good: the photos leave the memory and nothing else is sent. A save that
  /// has begun is finished.
  func close() {
    run?.cancel()
    identification?.cancel()
    resend()
    review.clear()
    overview = nil
    species = nil
    failure = nil
    resending = .none
    publish()
    stage = .closed
  }

  /// Saves the paid leaf check before the wait for the species: closing the page then loses only
  /// a name.
  private func finish(
    _ uploads: LiveUploads, _ store: LiveScanStore, _ report: (LiveReviewOutcome) -> Data?
  ) async {
    stage = .identifying
    let known = species
    if uploads.identity.value.isCurrent(owner) { await save(store, report) }
    if Task.isCancelled { return }
    await waitForSpecies()
    if saved == .saved, let species, species != known {
      store.setSpecies(review.pass, species)
    }
  }

  private func waitForSpecies() async {
    guard let identification else { return }
    let sleep = sleep
    let timer = Task {
      if (try? await sleep(Self.speciesWait)) != nil { identification.cancel() }
    }
    await identification.value
    timer.cancel()
  }

  /// The server's whole answer, or nil with `failure` set. While the pass can still be sent again
  /// this does not return: the photos stay in memory until the page is closed.
  private func check(_ uploads: LiveUploads, _ photos: [Data], _ locale: String) async
    -> LiveConfirmation?
  {
    while !Task.isCancelled {
      let sender = payer ?? uploads.identity.value.member
      payer = .some(sender)
      let problem: LiveFailure
      do {
        return try await retrying(Self.retryWaits) {
          try await uploads.confirm(photos, pass: self.review.pass, payer: sender) { update in
            self.receive(update, uploads, sender, locale)
          }
        }
      } catch let failure as LiveFailure {
        problem = failure
      } catch {
        return nil
      }
      failure = problem
      switch problem {
      case .temporary:
        await waitForResend(uploads.online)
      case .denied(let denial) where denial.guest:
        // Nothing was charged. The pass may go out as the account the guest signs in to.
        failed = true
        publish()
        stage = .done
        guard await uploads.identity.first(where: { $0.member != nil }) != nil else { return nil }
        payer = nil
        await waitForResend(nil)
        if Task.isCancelled { return nil }
        failed = false
        limitShown = false
        publish()
        stage = .checking
      case .denied, .final:
        return nil
      }
      failure = nil
    }
    return nil
  }

  private func receive(
    _ update: LiveUpdate, _ uploads: LiveUploads, _ sender: String?, _ locale: String
  ) {
    switch update {
    case .accepted: identify(uploads, sender, locale)
    case .leaf(let index, let result): if review.receive(index, result) { publish() }
    }
  }

  /// Runs beside the leaf check, once the server has taken the pass: sent earlier, it could spend
  /// the scan on a species name alone. Its failure never touches the leaves.
  private func identify(_ uploads: LiveUploads, _ sender: String?, _ locale: String) {
    guard let overview, !identified, identification == nil else { return }
    identification = Task {
      let answer = try? await retrying(Array(Self.retryWaits.prefix(Self.identifyRetries))) {
        try await uploads.identify(
          overview, pass: self.review.pass, locale: locale, payer: sender)
      }
      if Task.isCancelled { return }
      identification = nil
      guard let answer else { return }
      identified = true
      species = Self.species(answer)
      publish()
    }
  }

  /// The best named match, or nil.
  static func species(_ answer: SpeciesIdentification) -> LiveSpecies? {
    func text(_ value: String?) -> String? {
      value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? value : nil
    }
    guard answer.available == true else { return nil }
    let named = (answer.results ?? []).filter { match in
      let score = match.score ?? 0
      return text(match.scientific_name) != nil && score > 0 && score <= 1
    }
    return named.max { ($0.score ?? 0) < ($1.score ?? 0) }.map {
      LiveSpecies(scientific: $0.scientific_name, common: text($0.common_names?.first))
    }
  }

  /// Suspends until the user, or the return of the network, sends the pass again.
  private func waitForResend(_ online: LiveValue<Bool>?) async {
    resending = .offered
    let network = online.map { online in
      Task {
        var lost = false
        for await reachable in online.values() {
          if Task.isCancelled { return }
          if reachable && lost { resend() }
          lost = !reachable
          resending = lost ? .waitingForNetwork : .offered
        }
      }
    }
    await withCheckedContinuation { continuation in
      if Task.isCancelled { continuation.resume() } else { sendAgain = continuation }
    }
    network?.cancel()
    resending = .none
  }

  /// Runs once the whole batch is answered. Closing the page no longer stops it.
  private func save(_ store: LiveScanStore, _ report: (LiveReviewOutcome) -> Data?) async {
    guard saved != .saved, let outcome = review.outcome, review.complete else { return }
    let result = review.result(species)
    let usable = result.leaves.contains {
      ($0.response.map { $0.available != false } ?? false)
        || ($0.second?.response.map { $0.available != false } ?? false)
    }
    guard usable else { return }
    let now = clock()
    let scan = LiveScan(
      passID: review.pass, leaves: result.leaves, species: species, date: now, plant: plant)
    let done = await store.save(
      scan, overview: overview, photos: result.photos, secondPhotos: result.secondPhotos,
      report: report(outcome))
    if done { savedAt = now }
    saved = done ? .saved : .failed
  }

  /// Takes the complete batch, or nil for a check that failed for good.
  private func merge(_ batch: LiveConfirmation?) {
    guard review.awaiting else { return }
    failed = !review.merge(batch)
    publish()
  }

  private func publish() { data = review.result(species, checking: !failed) }

  /// Repeats `call` after each of `waits`, or after the server's own wait, while it may be
  /// repeated.
  private func retrying<T>(_ waits: [Int], _ call: () async throws -> T) async throws -> T {
    for wait in waits {
      do {
        let answer = try await call()
        try Task.checkCancellation()
        return answer
      } catch LiveFailure.temporary(let after, _) {
        try Task.checkCancellation()
        try await sleep(after ?? wait)
      }
    }
    let answer = try await call()
    try Task.checkCancellation()
    return answer
  }
}

/// The pass between the camera and its result page (Android's `LiveSessionHolder`). A stale page
/// cannot reach or close another pass.
@MainActor
final class LiveSessionHolder {
  static let handoffTimeout = 30_000
  private(set) var active: LiveSession?
  private let sleep: (_ milliseconds: Int) async throws -> Void

  init(
    sleep: @escaping (_ milliseconds: Int) async throws -> Void = {
      try await Task.sleep(nanoseconds: UInt64($0) * 1_000_000)
    }
  ) {
    self.sleep = sleep
  }

  /// Keeps the pass for the result page, and closes the one before it. A page that does not
  /// start the pass in time never opened, and its photos must not stay in memory.
  func publish(_ session: LiveSession) {
    guard active?.review !== session.review else { return }
    active?.close()
    active = session
    let sleep = sleep
    Task { [weak self, weak session] in
      guard (try? await sleep(Self.handoffTimeout)) != nil, let session,
        session.stage == .sending
      else { return }
      self?.close(session)
    }
  }

  func find(_ pass: UUID?) -> LiveSession? {
    active?.review.pass == pass ? active : nil
  }

  func close(_ session: LiveSession) {
    guard active === session else { return }
    active = nil
    session.close()
  }
}
