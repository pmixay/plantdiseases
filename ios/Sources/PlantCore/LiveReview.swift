import Foundation

/// One photo of a finished pass as it goes to the server, at most eight in a pass. The pass
/// builds these from its best photos.
struct LiveFrame {
  /// The leaf. A second view shares it with the leaf's own photo.
  let leaf: Int
  /// The target leaf in its own upright photo.
  let box: Box
  /// 0 the leaf's own photo, 1 a second view from another angle.
  var view = 0
  /// The leaf's place in the plant: 0 upper, 1 middle, 2 lower. Nil when unknown.
  var band: Int?
  /// The phone had already found this leaf healthy.
  var audit = false
  let jpeg: Data
  /// Offers the answer about the leaf's own photo to its evidence, which has the last word: it
  /// accepts one answer, and only for the photo it named best. A second view is not that photo,
  /// so its answer stands on the photo alone.
  var confirm: (Diagnosis) -> Bool = { _ in false }
}

/// What the server's answer adds to the pass's performance report.
struct LiveReviewOutcome: Equatable {
  var frontierStatus: String?
  /// The class of each leaf with a certain answer.
  var confirmed = [Int: String]()
  /// Submitted leaves that the phone had already found healthy.
  var audits = Set<Int>()
  /// Leaves with an answer from Frontier.
  var rechecked = Set<Int>()
}

/// The review of one pass (Android's `LiveReview`). `pass` is its single operation id: the
/// photos, their retries and the identification all carry it, so the server charges one live
/// scan for the plant.
@MainActor
final class LiveReview {
  let pass: UUID
  private(set) var frames: [LiveFrame]
  private(set) var outcome: LiveReviewOutcome?
  private var overview: Data?
  /// Answers by position in `frames`. While `awaiting` they may still be replaced.
  private var responses = [Int: Diagnosis]()
  private var confirmed = Set<Int>()
  private(set) var awaiting = false
  private(set) var requested = false
  /// The whole batch is answered. Before that there is no plant verdict.
  private(set) var complete = false

  init(frames: [LiveFrame], overview: Data? = nil, pass: UUID = UUID()) {
    self.frames = frames
    self.overview = overview
    self.pass = pass
  }

  var hasOverview: Bool { overview != nil }

  /// The wide photo for the identification. It may be claimed only once.
  func takePlant() -> Data? {
    defer { overview = nil }
    return overview
  }

  func begin() -> [LiveFrame] {
    guard !requested, !frames.isEmpty else { return [] }
    requested = true
    awaiting = true
    return frames
  }

  /// One answer of a batch still being checked. A later one for the same `index` replaces it.
  func receive(_ index: Int, _ response: Diagnosis) -> Bool {
    guard awaiting, frames.indices.contains(index) else { return false }
    responses[index] = response
    return true
  }

  /// A malformed, late or partial batch cannot shift one leaf's answer onto another.
  @discardableResult
  func merge(_ answer: LiveConfirmation?) -> Bool {
    guard awaiting else { return false }
    awaiting = false
    guard let answer, answer.available == true, let results = answer.results,
      results.count == frames.count
    else { return false }
    for (index, result) in results.enumerated() {
      responses[index] = result
      let frame = frames[index]
      if frame.view == 0 ? frame.confirm(result) : result.canConfirmLeaf(frame.box) {
        confirmed.insert(index)
      }
    }
    complete = true
    var outcome = LiveReviewOutcome(frontierStatus: answer.frontier?.status)
    for leaf in leaves() {
      let row = LiveLeafRow(leaf)
      if row.certain, let key = row.answer?.class_name { outcome.confirmed[leaf.id] = key }
    }
    outcome.audits = Set(frames.filter(\.audit).map(\.leaf))
    outcome.rechecked = Set(
      frames.indices.filter { responses[$0]?.family == "frontier" }.map { frames[$0].leaf })
    self.outcome = outcome
    return true
  }

  /// The submitted leaves in order, each with its answers so far.
  func leaves() -> [LiveScanLeaf] {
    views().map { indexes in
      let index = indexes[0]
      let frame = frames[index]
      let second = indexes.dropFirst().first.map {
        LiveLeafView(box: frames[$0].box, response: responses[$0], confirmed: isConfirmed($0))
      }
      return LiveScanLeaf(
        id: frame.leaf, box: frame.box, response: responses[index], confirmed: isConfirmed(index),
        band: frame.band, second: second)
    }
  }

  /// What the result page shows right now. `checking` is false while the pass waits and no photo
  /// is being checked.
  func result(_ species: LiveSpecies?, checking: Bool = true) -> LiveResultData {
    let views = views()
    let open = checking && (awaiting || !requested)
    let unanswered = frames.indices.filter { responses[$0] == nil }.map { frames[$0].leaf }
    return LiveResultData(
      leaves: leaves(), photos: views.map { photo($0[0]) },
      secondPhotos: views.map { $0.count > 1 ? photo($0[1]) : nil },
      pending: open ? Set(unanswered) : [], complete: complete, species: species)
  }

  func clear() {
    awaiting = false
    complete = false
    overview = nil
    responses = [:]
    confirmed = []
    frames = []
  }

  /// Positions in `frames` by leaf, its own photo before its second view.
  private func views() -> [[Int]] {
    var order = [Int]()
    var groups = [Int: [Int]]()
    for (index, frame) in frames.enumerated() {
      if groups[frame.leaf] == nil { order.append(frame.leaf) }
      groups[frame.leaf, default: []].append(index)
    }
    return order.map { leaf in
      (groups[leaf] ?? []).sorted { (frames[$0].view, $0) < (frames[$1].view, $1) }
    }
  }

  private func photo(_ index: Int) -> LivePhoto {
    let jpeg = frames[index].jpeg
    return { jpeg }
  }

  private func isConfirmed(_ index: Int) -> Bool {
    complete
      ? confirmed.contains(index)
      : responses[index]?.canConfirmLeaf(frames[index].box) == true
  }
}
