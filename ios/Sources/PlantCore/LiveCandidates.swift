import Foundation

// The photos a pass keeps to send (Android's `LiveCandidates` and `UploadGuard`).

/// The last check of a leaf photo on the phone. The pass never keeps a photo that fails it, so
/// such a photo is neither sent nor charged. The quality is that of the photographed frame.
enum UploadGuard {
  static let maxBytes = 1_048_576

  static func accepts(_ photo: LeafPhoto, _ quality: Quality) -> Bool {
    sendable(photo.jpeg, photo.box) && photo.width <= LiveTuning.PHOTO_MAX_SIDE
      && photo.height <= LiveTuning.PHOTO_MAX_SIDE
      && quality.cropShortSidePx >= LiveTuning.PHOTO_MIN_SIDE && quality.usable
  }

  static func sendable(_ jpeg: Data, _ box: Box) -> Bool {
    (1...maxBytes).contains(jpeg.count) && box.valid
  }
}

/// An upright JPEG of one leaf, with the leaf's box normalized to that photo and its sides in
/// pixels.
struct LeafPhoto {
  var jpeg: Data
  var box: Box
  var width = 0
  var height = 0
}

/// One pass retains the best photo of a few leaves, two more than one request carries, each with
/// at most one second view. A later, less sharp observation can change a track's state without
/// replacing its best frame. Re-read the ledger before ranking or applying a response. The
/// camera thread fills it and the review answers on the main thread, so every entry locks.
final class LiveCandidates {
  /// Two more than one request carries, because a later vote can change the order.
  private static let kept = LiveTuning.SAMPLE_SIZE + 2
  private static let notDiseases: Set<String> = ["healthy", "not_a_plant", "unknown"]

  private struct Photo {
    let timestampMs: Int
    let box: Box
    let jpeg: Data
  }

  private final class Leaf {
    let id: Int
    let ledger: EvidenceLedger
    var photo: Photo?
    var second: Photo?

    init(_ id: Int, _ ledger: EvidenceLedger) {
      self.id = id
      self.ledger = ledger
    }

    var verdict: LeafVerdict { ledger.verdict }
    var audit: Bool { verdict.state == .healthy }
    var priority: Bool { verdict.flagged }
    var risk: Float {
      verdict.probabilities.filter { !LiveCandidates.notDiseases.contains($0.key) }.values.max()
        ?? 0
    }

    /// The ledger names the photos to keep. The best one may step back to the second view.
    func add(_ added: Photo) {
      let photos = [photo, second, added].compactMap { $0 }
      photo = photos.last { $0.timestampMs == verdict.bestTimestampMs }
      second = photos.last { $0.timestampMs == ledger.alternateMs }
    }
  }

  private let lock = NSLock()
  private var leaves = [Int: Leaf]()
  private var samples = [Int: SampleRegion]()
  private var bands = [Int: Int]()
  private var chosen = Set<Int>()

  /// Leaves with a photo.
  var size: Int { lock.withLock { leaves.count } }

  // The best photo may predate the final vote. Keep sample membership independent of its
  // timestamp.
  func markSample(_ id: Int, _ region: SampleRegion) { lock.withLock { samples[id] = region } }

  func markChosen(_ id: Int) {
    lock.withLock { if leaves[id] != nil { chosen.insert(id) } }
  }

  func markBand(_ id: Int, _ band: Int) { lock.withLock { bands[id] = band } }

  func offer(
    _ trackId: Int, _ ledger: EvidenceLedger, _ timestampMs: Int, _ box: Box, _ jpeg: Data,
    selected: Bool = false
  ) {
    lock.withLock {
      let best = ledger.verdict.bestTimestampMs
      if ledger.verdict.serverConfirmed
        || (timestampMs != best && timestampMs != ledger.alternateMs)
      {
        return
      }
      if !UploadGuard.sendable(jpeg, box) { return }
      let previous = leaves[trackId]
      if let previous, previous.ledger !== ledger { return }
      // A second view needs its leaf's own photo, or there is no answer to compare it with.
      if previous == nil && timestampMs != best { return }

      let leaf = previous ?? Leaf(trackId, ledger)
      if selected { chosen.insert(trackId) }
      leaf.add(Photo(timestampMs: timestampMs, box: box, jpeg: jpeg))
      leaves[trackId] = leaf
      trim()
    }
  }

  /// At most eight photos: the best one of each leaf first, then second views in the slots left.
  /// Leaves the phone already found healthy fill the slots too, because only the server's answer
  /// counts.
  func select() -> [LiveFrame] {
    lock.withLock {
      let sent = trim().prefix(LiveTuning.SAMPLE_SIZE)
      let seconds = sent.filter { $0.second != nil }
        .stablySorted { first, second in
          if first.priority != second.priority { return first.priority }
          return chosen.contains(first.id) && !chosen.contains(second.id)
        }
        .prefix(LiveTuning.SAMPLE_SIZE - sent.count)
      return sent.compactMap { frame($0, $0.photo, 0) }
        + seconds.compactMap { frame($0, $0.second, 1) }
    }
  }

  func clear() {
    lock.withLock {
      leaves.removeAll()
      samples.removeAll()
      bands.removeAll()
      chosen.removeAll()
    }
  }

  private func frame(_ leaf: Leaf, _ photo: Photo?, _ view: Int) -> LiveFrame? {
    guard let photo else { return nil }
    let revision = leaf.ledger.revision
    var frame = LiveFrame(
      leaf: leaf.id, box: photo.box, view: view, band: bands[leaf.id], audit: leaf.audit,
      jpeg: photo.jpeg)
    // Confirms the leaf's own photo. The answer for a second view never touches the ledger.
    if view == 0 {
      frame.confirm = { [self] answer in
        lock.withLock {
          guard leaves[leaf.id] === leaf, leaf.photo?.timestampMs == photo.timestampMs,
            leaf.ledger.revision == revision, answer.canConfirmLeaf(photo.box)
          else { return false }
          return leaf.ledger.confirmServer(
            diseased: answer.is_healthy != true, submittedTimestampMs: photo.timestampMs
          ).serverConfirmed
        }
      }
    }
    return frame
  }

  /// Suspicious leaves first, then unclear and healthy ones. In each group tapped leaves lead,
  /// then the highest risk.
  @discardableResult
  private func trim() -> [Leaf] {
    let ranked = leaves.values
      .filter {
        guard let photo = $0.photo else { return false }
        return !$0.verdict.serverConfirmed && photo.timestampMs == $0.verdict.bestTimestampMs
      }
      .sorted { first, second in
        if first.risk != second.risk { return first.risk > second.risk }
        let views = (first.verdict.independentViews, second.verdict.independentViews)
        return views.0 != views.1 ? views.0 > views.1 : first.id < second.id
      }
    let groups = [
      ranked.filter(\.priority), ranked.filter { !$0.priority && !$0.audit },
      ranked.filter { !$0.priority && $0.audit },
    ]
    let keep = Array(groups.flatMap(tappedFirst).prefix(Self.kept))
    let retained = Set(keep.map(\.id))
    for (id, leaf) in leaves where !retained.contains(id) {
      if let photo = leaf.photo { leaf.ledger.evicted(photo.timestampMs) }
      leaves[id] = nil
    }
    chosen.formIntersection(retained)
    return keep
  }

  private func tappedFirst(_ group: [Leaf]) -> [Leaf] {
    group.filter { chosen.contains($0.id) }
      + preferSpread(group.filter { !chosen.contains($0.id) })
  }

  /// First representative of each sampled region, then other samples, then the original ranking.
  private func preferSpread(_ ranked: [Leaf]) -> [Leaf] {
    var seen = Set<SampleRegion>()
    var first = [Leaf]()
    var rest = [Leaf]()
    var other = [Leaf]()
    for leaf in ranked {
      guard let region = samples[leaf.id] else {
        other.append(leaf)
        continue
      }
      if seen.insert(region).inserted { first.append(leaf) } else { rest.append(leaf) }
    }
    return first + rest + other
  }
}
