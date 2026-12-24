import Foundation

// What one leaf has shown so far (Android's `EvidenceLedger`).

/// One camera position relative to a leaf, when AR knows it.
struct LeafPose: Equatable {
  var azimuthDegrees: Float
  var distanceMeters: Float
  var leafRelative = false
  var cameraSector: Int?
  var elevationDegrees: Float = 0

  private static let roundingDegrees = 1e-3

  var valid: Bool {
    azimuthDegrees.isFinite && elevationDegrees.isFinite && distanceMeters.isFinite
      && distanceMeters > 0
  }

  /// Azimuth alone jumps when the camera is almost above the leaf, so compare whole view
  /// directions.
  func distinctFrom(_ other: LeafPose) -> Bool {
    let distanceChange = abs(distanceMeters - other.distanceMeters) / other.distanceMeters
    if distanceChange >= LiveTuning.VIEW_DISTANCE { return true }
    func radians(_ degrees: Float) -> Double { Double(degrees) / 180 * .pi }
    let turn = radians(azimuthDegrees - other.azimuthDegrees)
    let here = radians(elevationDegrees)
    let there = radians(other.elevationDegrees)
    let cosine = sin(here) * sin(there) + cos(here) * cos(there) * cos(turn)
    let angle = acos(min(max(cosine, -1), 1)) * 180 / .pi
    return angle >= Double(LiveTuning.VIEW_DEGREES) - Self.roundingDegrees
  }
}

/// Only an accepted server confirmation may turn a leaf red. The report writes Android's names.
enum LeafState: String, Codable {
  case scanning = "SCANNING"
  case seen = "SEEN"
  case unsure = "UNSURE"
  case healthy = "HEALTHY"
  case diseased = "DISEASED"
}

struct LeafVerdict: Equatable {
  let state: LeafState
  let independentViews: Int
  let probabilities: [String: Float]
  let bestTimestampMs: Int?
  let serverConfirmed: Bool

  init(
    state: LeafState = .scanning, independentViews: Int = 0, probabilities: [String: Float] = [:],
    bestTimestampMs: Int? = nil, serverConfirmed: Bool = false
  ) {
    precondition(state != .diseased || serverConfirmed, "only the server turns a leaf red")
    self.state = state
    self.independentViews = independentViews
    self.probabilities = probabilities
    self.bestTimestampMs = bestTimestampMs
    self.serverConfirmed = serverConfirmed
  }

  var flagged: Bool { state == .unsure || state == .diseased }
  var finished: Bool {
    serverConfirmed || state == .healthy || independentViews >= EvidenceLedger.maxViews
  }

  fileprivate func with(best: Int?) -> LeafVerdict {
    LeafVerdict(
      state: state, independentViews: independentViews, probabilities: probabilities,
      bestTimestampMs: best, serverConfirmed: serverConfirmed)
  }
}

/// A ledger belongs to exactly one track. The caller keeps the leaf photos taken at
/// `verdict.bestTimestampMs` and at `alternateMs`, not one for every vote. The mean is for
/// guidance only. `temperature` is the fitted correction for votes of one leaf that are not
/// really independent.
final class EvidenceLedger {
  static let maxViews = 4

  private struct View {
    let quality: Quality
    let probabilities: [String: Float]
    let embeddingHash: Int64?
    let pose: LeafPose?
    /// The frame shows the whole leaf.
    let complete: Bool
    /// Size in unzoomed pixels: a zoom step alone is not a new vantage point.
    let scale: Float

    func distinctFrom(_ other: View) -> Bool {
      if let pose, let theirs = other.pose, pose.leafRelative == theirs.leafRelative {
        return pose.distinctFrom(theirs)
      }
      // In 2D require both a change of appearance and a change of scale. A cut at the frame edge
      // changes both from the same spot, so only whole leaves can be compared. No embedding
      // means no claim that this is a new vantage point.
      guard complete, other.complete, let embeddingHash, let theirs = other.embeddingHash else {
        return false
      }
      let hamming = (embeddingHash ^ theirs).nonzeroBitCount
      return hamming >= 10 && abs(scale / other.scale - 1) >= 0.15
    }
  }

  private struct Photo {
    let timestampMs: Int
    let view: View
    let rank: Float
    let capture: Bool

    /// A whole leaf beats a clipped one, whatever their size and sharpness. A tap wins a tie.
    func beats(_ other: Photo?) -> Bool {
      guard let other else { return true }
      if view.complete != other.view.complete { return view.complete }
      return rank > other.rank || (capture && rank == other.rank)
    }
  }

  private let temperature: Float
  private var views = [View]()
  private var best: Photo?
  private var alternate: Photo?
  private var lastTimestamp = -1
  private(set) var lastAcceptedMs = -1
  private(set) var firstAcceptedMs = -1

  /// How much the camera has zoomed in since the pass began.
  var zoom: Float = 1

  /// Accepted observations, independent or not. They settle a leaf but never colour it.
  private(set) var looks = 0
  private(set) var verdict = LeafVerdict() {
    didSet { revision += 1 }
  }
  /// Changes with every new verdict, also one that says the same.
  private(set) var revision = 0

  init(temperature: Float = 1) {
    self.temperature = temperature
  }

  /// The best photo from a view independent of the best photo's view.
  var alternateMs: Int? { alternate?.timestampMs }
  var hasCompletePhoto: Bool { best?.view.complete == true }

  /// A later usable frame can compete again once the bounded queue evicts this photo.
  func evicted(_ timestampMs: Int) {
    if verdict.serverConfirmed || verdict.bestTimestampMs != timestampMs { return }
    best = nil
    alternate = nil
    verdict = verdict.with(best: nil)
  }

  /// Only for an accepted server verdict on this track's selected frame. Never call it for an
  /// error, rejection or abstention. The submitted timestamp keeps a late reply from confirming
  /// a different frame. The local probabilities stay as they were, for comparison with the
  /// server.
  @discardableResult
  func confirmServer(diseased: Bool, submittedTimestampMs: Int?) -> LeafVerdict {
    guard !verdict.serverConfirmed, let submittedTimestampMs,
      submittedTimestampMs == verdict.bestTimestampMs
    else { return verdict }
    verdict = LeafVerdict(
      state: diseased ? .diseased : .healthy, independentViews: verdict.independentViews,
      probabilities: verdict.probabilities, bestTimestampMs: verdict.bestTimestampMs,
      serverConfirmed: true)
    return verdict
  }

  /// Pass the model's original probability vector and rejection flag. Never convert rejected
  /// logits, poor crops or an out-of-order callback into a healthy vote.
  @discardableResult
  func observe(
    _ timestampMs: Int, _ probabilities: [String: Float], _ quality: Quality, abstained: Bool,
    embeddingHash: Int64? = nil, pose: LeafPose? = nil, isolated: Bool = false,
    capture: Bool = false, photoOnly: Bool = false, complete: Bool = true,
    canStorePhoto: () -> Bool = { true }
  ) -> LeafVerdict {
    if verdict.serverConfirmed || timestampMs <= lastTimestamp { return verdict }
    lastTimestamp = timestampMs
    if abstained || !quality.usable || !acceptable(probabilities) { return verdict }
    if pose?.valid == false { return verdict }
    lastAcceptedMs = timestampMs
    if looks == 0 { firstAcceptedMs = timestampMs }
    looks += 1
    let view = View(
      quality: quality, probabilities: probabilities, embeddingHash: embeddingHash, pose: pose,
      complete: complete, scale: Float(quality.cropShortSidePx) / zoom)
    // A crop of an isolated leaf has no neighbours in it. Prefer such a quality-approved photo,
    // without changing its vote weight.
    let rank = quality.photoRank + (isolated ? 1 : 0)
    keep(Photo(timestampMs: timestampMs, view: view, rank: rank, capture: capture), canStorePhoto)
    if photoOnly || views.count == Self.maxViews { return verdict }
    if views.contains(where: { !view.distinctFrom($0) }) {
      // The whole leaf takes the place of a piece that was seen first. A suspicion stays: the
      // piece may have been a closer look.
      let piece = views.count == 1 && !views[0].complete
      if !complete || verdict.flagged || !piece { return verdict }
      views.removeAll()
    }
    views.append(view)

    let totalWeight = views.reduce(0.0) { $0 + Double($1.quality.weight) }
    var fused = [String: Float]()
    for key in probabilities.keys {
      let total = views.reduce(0.0) {
        $0 + Double($1.probabilities[key] ?? 0) * Double($1.quality.weight)
      }
      fused[key] = Float(total / totalWeight)
    }
    let calibrated = softened(fused)
    verdict = LeafVerdict(
      state: state(for: calibrated), independentViews: views.count, probabilities: calibrated,
      bestTimestampMs: verdict.bestTimestampMs)
    return verdict
  }

  /// Do not give up an earlier photo when encoding the replacement fails.
  private func keep(_ photo: Photo, _ canStorePhoto: () -> Bool) {
    let previous = best
    if photo.beats(previous) {
      if !canStorePhoto() { return }
      best = photo
      verdict = verdict.with(best: photo.timestampMs)
      let others = [alternate, previous].compactMap { $0 }
        .filter { $0.view.distinctFrom(photo.view) }
      alternate = others.dropFirst().reduce(others.first) { $1.beats($0) ? $1 : $0 }
    } else if let previous, photo.beats(alternate), photo.view.distinctFrom(previous.view) {
      if canStorePhoto() { alternate = photo }
    }
  }

  private func softened(_ fused: [String: Float]) -> [String: Float] {
    if temperature == 1 { return fused }
    let powered = fused.mapValues { pow(Double($0), 1 / Double(temperature)) }
    let total = Self.sum(powered)
    return powered.mapValues { Float($0 / total) }
  }

  /// Sums in the order of the classes. A dictionary has another order on every start, and the
  /// last digit of a sum depends on it.
  private static func sum<Number: FloatingPoint>(_ values: [String: Number]) -> Number {
    values.keys.sorted().reduce(0) { $0 + values[$1]! }
  }

  private func acceptable(_ probabilities: [String: Float]) -> Bool {
    if !views.isEmpty && Set(probabilities.keys) != Set(verdict.probabilities.keys) { return false }
    for (key, p) in probabilities {
      if key.allSatisfy(\.isWhitespace) || !(0...1).contains(p) { return false }
    }
    if abs(Self.sum(probabilities) - 1) > 0.0001 { return false }
    let rejected = probabilities["not_a_plant"] ?? 0
    let unknown = probabilities["unknown"] ?? 0
    return (probabilities.values.max() ?? 0) > max(rejected, unknown)
  }

  private func state(for fused: [String: Float]) -> LeafState {
    let healthy = fused["healthy"] ?? 0
    let alternative = fused.filter { $0.key != "healthy" }.values.max() ?? 0
    // Hysteresis applies to the outline, never to the model's winning class. Leave green
    // immediately on a concerning alternative or a conflicting view.
    let greenFloor: Float = verdict.state == .healthy ? 0.80 : 0.90
    let seenFloor: Float = verdict.state == .unsure ? 0.85 : 0.75
    let consistent = views.allSatisfy { ($0.probabilities["healthy"] ?? 0) > 0.5 }
    if !consistent || alternative >= 0.12 { return .unsure }
    if views.count >= 2 && healthy >= greenFloor { return .healthy }
    return healthy < seenFloor || views.count == Self.maxViews ? .unsure : .seen
  }
}
