import Foundation

// Which box is which leaf from one update to the next (Android's `LeafTracker`). Times are
// milliseconds of a clock that never goes back.

/// Coordinates in the upright image, normalized to 0...1 before the preview's crop.
struct Box: Equatable {
  var left: Float
  var top: Float
  var right: Float
  var bottom: Float

  var width: Float { right - left }
  var height: Float { bottom - top }
  var centerX: Float { (left + right) / 2 }
  var centerY: Float { (top + bottom) / 2 }

  var valid: Bool {
    left >= 0 && top >= 0 && right <= 1 && bottom <= 1 && width > 0 && height > 0
  }

  func shifted(_ dx: Float, _ dy: Float) -> Box {
    Box(left: left + dx, top: top + dy, right: right + dx, bottom: bottom + dy)
  }

  /// The same region after the picture is enlarged around its centre. It may reach outside the
  /// frame.
  func enlarged(_ ratio: Float) -> Box {
    Box(
      left: 0.5 + (left - 0.5) * ratio, top: 0.5 + (top - 0.5) * ratio,
      right: 0.5 + (right - 0.5) * ratio, bottom: 0.5 + (bottom - 0.5) * ratio)
  }

  func similarSize(_ other: Box) -> Bool {
    let similar: ClosedRange<Float> = 0.7...1.43
    return similar.contains(width / other.width) && similar.contains(height / other.height)
  }

  func iou(_ other: Box) -> Float {
    let w = min(right, other.right) - max(left, other.left)
    let h = min(bottom, other.bottom) - max(top, other.top)
    if w <= 0 || h <= 0 { return 0 }
    let intersection = w * h
    return intersection / (width * height + other.width * other.height - intersection)
  }
}

struct LeafDetection: Equatable {
  var box: Box
  var score: Float
}

struct LeafTrack: Equatable {
  var id: Int
  var box: Box
  var score: Float
  var lastSeenMs: Int
  var world: ArWorldPoint?
  /// Two readings in a row put the leaf at the same place in space.
  var stableDepth = false
}

/// Kotlin's `roundToInt`: a half goes up, also below zero.
func liveRound(_ value: Float) -> Int { Int((Double(value) + 0.5).rounded(.down)) }

extension Sequence {
  /// `sorted` that leaves equal elements in their order. Kotlin's `sortedWith` promises that,
  /// Swift's sort does not.
  func stablySorted(by before: (Element, Element) -> Bool) -> [Element] {
    enumerated().sorted { first, second in
      if before(first.element, second.element) { return true }
      return !before(second.element, first.element) && first.offset < second.offset
    }.map(\.element)
  }
}

/// Vote for a common translation before requiring any overlap. Only adjacent observations vote.
private struct PanEstimate {
  private static let side = 17
  private static let scale: Float = 32

  private var votes = [Int](repeating: 0, count: side * side)
  private var source = [Int](repeating: -1, count: side * side)
  private var destinations = [UInt64](repeating: 0, count: side * side)
  private var dx = [Float](repeating: 0, count: side * side)
  private var dy = [Float](repeating: 0, count: side * side)

  mutating func estimate(_ previous: [LeafTrack], _ current: [LeafDetection], hadConsensus: Bool)
    -> (dx: Float, dy: Float)?
  {
    let count = min(previous.count, current.count)
    if count < 2 { return nil }
    self = PanEstimate()
    let side = Self.side
    for (i, track) in previous.enumerated() {
      let before = track.box
      for (j, leaf) in current.enumerated() {
        if !before.similarSize(leaf.box) { continue }
        let x = leaf.box.centerX - before.centerX
        let y = leaf.box.centerY - before.centerY
        let column = liveRound(x * Self.scale) + side / 2
        let row = liveRound(y * Self.scale) + side / 2
        if !(0..<side).contains(column) || !(0..<side).contains(row) { continue }
        let bin = row * side + column
        // The merged list has at most 64 boxes. Count each end once per translation.
        let bit: UInt64 = 1 &<< UInt64(j)
        if source[bin] == i || destinations[bin] & bit != 0 { continue }
        source[bin] = i
        destinations[bin] |= bit
        votes[bin] += 1
        dx[bin] += x
        dy[bin] += y
      }
    }
    var best = 0
    for bin in votes.indices where votes[bin] > votes[best] { best = bin }
    let support = votes[best]
    if support < 2 || support * 5 < count { return nil }
    // Preserve opposing velocities at a crossing. After a common pan, two stationary votes
    // instead tell us that the camera stopped.
    if support == 2 && best == votes.count / 2 && !hadConsensus { return nil }
    if votes.indices.contains(where: { $0 != best && votes[$0] == support }) { return nil }
    return (dx[best] / Float(support), dy[best] / Float(support))
  }
}

/// Session-local, for one thread. Only strong detections can start a track. A weak detection can
/// rescue an unmatched track but can never steal a strong match. These association scores are
/// separate from the detector's own score and NMS gates.
final class LeafTracker {
  static let startScore: Float = 0.5
  static let imageTtlMs = 1_000
  private static let keepScore: Float = 0.15
  private static let minimumIou: Float = 0.25
  private static let lockTtlMs = 1_800
  private static let depthTtlMs = 5_000
  private static let maxDriftMeters: Float = 0.025
  /// Largest centre offset of a low-overlap match: two bins of the pan vote, or a wide search
  /// without one.
  private static let consensusReach: Float = 1 / 16
  private static let recoveryReach: Float = 0.12

  private struct Motion {
    var track: LeafTrack
    var vx: Float = 0
    var vy: Float = 0
    var carried: Box?

    func enlarged(_ ratio: Float) -> Motion {
      var next = self
      next.track.box = track.box.enlarged(ratio)
      next.vx = vx * ratio
      next.vy = vy * ratio
      next.carried = carried?.enlarged(ratio)
      return next
    }

    func predict(_ now: Int) -> Box {
      if let carried { return carried }
      // Extrapolate over a short dropout only. A single jittery frame should not send a
      // prediction across the whole screen during a long pause.
      let dt = Float(min(now - track.lastSeenMs, 250))
      return track.box.shifted(dt * vx, dt * vy)
    }

    func matched(_ detection: LeafDetection, _ now: Int, _ point: ArWorldPoint?) -> Motion {
      let b = detection.box
      let old = track.box
      let dt = Float(now - track.lastSeenMs)
      let dx = ((b.left + b.right) - (old.left + old.right)) / 2
      let dy = ((b.top + b.bottom) - (old.top + old.bottom)) / 2
      var stable = false
      if let before = track.world, let point {
        stable = point.distance(to: before) <= LeafTracker.maxDriftMeters
      }
      let next = LeafTrack(
        id: track.id, box: b, score: detection.score, lastSeenMs: now, world: point,
        stableDepth: stable)
      // A rescan may be from a different camera pose. The jump across the expired image window
      // is not a velocity for the next frame.
      if now - track.lastSeenMs >= LeafTracker.imageTtlMs { return Motion(track: next) }
      return Motion(track: next, vx: dx / dt, vy: dy / dt)
    }
  }

  private struct Match {
    /// Position in `tracks`.
    let track: Int
    let index: Int
    let iou: Float
  }

  /// In the order of their IDs, which is the order they came in.
  private var tracks = [Motion]()
  private var unmatched = [LeafTrack]()
  private var pan = PanEstimate()
  private var hadConsensus = false
  private var previous = [LeafTrack]()
  private var nextId = 1
  private var lastTimestamp = -1

  /// Tracks still alive. A stable 3D location is kept for a short rescan. Discard ledgers after
  /// expiry.
  var activeIds: Set<Int> { Set(tracks.map(\.track.id)) }

  /// The camera zoomed by `ratio` around the centre, so every known box grew or shrank with the
  /// picture.
  func rescale(_ ratio: Float) {
    if !ratio.isFinite || ratio <= 0 || ratio == 1 { return }
    tracks = tracks.map { $0.enlarged(ratio) }
    previous = seen(at: lastTimestamp)
  }

  /// Clear session state before a new camera pass.
  func reset() {
    tracks.removeAll()
    hadConsensus = false
    previous = []
    nextId = 1
    lastTimestamp = -1
  }

  /// Returns only observed leaves. Predicted boxes must never contribute evidence.
  func update(
    _ detections: [LeafDetection], _ timestampMs: Int, depth: ArDepthSnapshot? = nil,
    locked: Int? = nil
  ) -> [LeafTrack] {
    if timestampMs <= lastTimestamp { return [] }
    tracks.removeAll {
      let ttl =
        $0.track.stableDepth
        ? Self.depthTtlMs : $0.track.id == locked ? Self.lockTtlMs : Self.imageTtlMs
      return timestampMs - $0.track.lastSeenMs >= ttl
    }
    unmatched.removeAll()
    let kept = Self.keepScore...1
    let usable = detections.filter { $0.box.valid && kept.contains($0.score) }
    let strong = usable.filter { $0.score >= Self.startScore }
    let weak = usable.filter { $0.score < Self.startScore }
    let shift =
      timestampMs - lastTimestamp < Self.imageTtlMs
      ? pan.estimate(previous, strong, hadConsensus: hadConsensus) : nil
    hadConsensus = shift != nil
    if let shift {
      for i in tracks.indices {
        tracks[i].carried = (tracks[i].carried ?? tracks[i].track.box).shifted(shift.dx, shift.dy)
      }
    }
    associate(strong, strong: true, timestampMs, depth)
    associate(weak, strong: false, timestampMs, depth)
    tracks += unmatched.map { Motion(track: $0) }
    lastTimestamp = timestampMs
    previous = seen(at: timestampMs)
    return previous
  }

  private func seen(at time: Int) -> [LeafTrack] {
    tracks.map(\.track).filter { $0.lastSeenMs == time }
  }

  private func associate(
    _ detections: [LeafDetection], strong: Bool, _ now: Int, _ depth: ArDepthSnapshot?
  ) {
    if detections.isEmpty { return }
    var matches = [Match]()
    var spatial = [Match]()
    var recovery = [Match]()
    var used = [Bool](repeating: false, count: detections.count)
    // Most leaves just agreed on where the picture moved. A box that far from its place is
    // another leaf.
    let reach = hadConsensus ? Self.consensusReach : Self.recoveryReach
    let positions = detections.map { depth?.position($0.box) }
    for (slot, motion) in tracks.enumerated() {
      if motion.track.lastSeenMs == now { continue }
      let stale = now - motion.track.lastSeenMs >= Self.imageTtlMs
      if stale && !strong { continue }
      let predicted = motion.predict(now)
      for (index, detection) in detections.enumerated() {
        if let before = motion.track.world, let point = positions[index] {
          let distance = before.distance(to: point)
          if distance > Self.maxDriftMeters * 2 { continue }
          if motion.track.stableDepth, detection.score >= Self.startScore,
            distance <= Self.maxDriftMeters,
            depth?.reprojectsInside(before, detection.box) == true
          {
            spatial.append(Match(track: slot, index: index, iou: 2))
          }
        }
        // Stable AR tracks still require depth beyond the image window.
        if stale && motion.track.stableDepth { continue }
        // Prefer the extrapolation. Keep a discounted stationary hypothesis for a sudden stop,
        // especially after an occlusion.
        let overlap = predicted.iou(detection.box)
        let stationary =
          motion.carried == nil ? 0.8 * motion.track.box.iou(detection.box) : 0
        let iou = max(overlap, stationary)
        if !stale && iou >= Self.minimumIou {
          matches.append(Match(track: slot, index: index, iou: iou))
        } else if strong && predicted.similarSize(detection.box) {
          let dx = abs(predicted.centerX - detection.box.centerX)
          let dy = abs(predicted.centerY - detection.box.centerY)
          let near =
            dx <= min(reach, predicted.width * 0.85) && dy <= min(reach, predicted.height * 0.85)
          if near && (!stale || overlap >= Self.minimumIou) {
            recovery.append(Match(track: slot, index: index, iou: 0))
          }
        }
      }
    }
    func assign(_ match: Match) {
      if used[match.index] || tracks[match.track].track.lastSeenMs == now { return }
      tracks[match.track] = tracks[match.track].matched(
        detections[match.index], now, positions[match.index])
      used[match.index] = true
    }
    // Reject ambiguous depth matches in either direction. A merge of two physical leaves could
    // otherwise combine unrelated classification votes.
    (matches + Self.unique(spatial)).stablySorted { $0.iou > $1.iou }.forEach(assign)
    // Only unmatched endpoints can compete for a low-overlap recovery.
    recovery.removeAll { used[$0.index] || tracks[$0.track].track.lastSeenMs == now }
    Self.unique(recovery).forEach(assign)
    if strong {
      for (index, detection) in detections.enumerated() where !used[index] {
        unmatched.append(
          LeafTrack(
            id: nextId, box: detection.box, score: detection.score, lastSeenMs: now,
            world: positions[index]))
        nextId += 1
      }
    }
  }

  private static func unique(_ options: [Match]) -> [Match] {
    let choices = Dictionary(grouping: options, by: \.track)
    let contenders = Dictionary(grouping: options, by: \.index)
    return options.filter { choices[$0.track]?.count == 1 && contenders[$0.index]?.count == 1 }
  }
}
