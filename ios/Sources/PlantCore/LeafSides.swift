import Foundation

/// A photo needs a new direction. A vote can also come from a different distance.
struct LeafSides {
  struct View {
    let rank: Float
    let pose: LeafPose?
    let hash: UInt64?
    let size: Int

    func angle(_ other: LeafPose?) -> Float? {
      guard let pose, let other, pose.valid, other.valid, pose.relativeToLeaf == other.relativeToLeaf else { return nil }
      return pose.turn(to: other)
    }

    func differs(_ other: Self) -> Bool {
      let bits: Int
      if let hash, let next = other.hash { bits = (hash ^ next).nonzeroBitCount } else { bits = 0 }
      if let turn = angle(other.pose) { return turn >= 15 || bits >= 24 }
      return bits >= 10 && abs(Float(size) / Float(other.size) - 1) >= 0.15
    }
  }

  let limit: Int
  private var kept = [(view: View, photo: LeafPhoto)]()
  init(_ limit: Int) { self.limit = min(3, max(1, limit)) }
  var count: Int { kept.count }
  var missing: Int { limit - count }

  func turned(_ pose: LeafPose?) -> Bool {
    kept.allSatisfy { ($0.view.angle(pose) ?? 0) >= 15 }
  }

  func wants(_ view: View) -> Bool {
    let alike = kept.filter { !$0.view.differs(view) }
    if alike.isEmpty { return missing > 0 }
    return alike.count == 1 && view.rank >= alike[0].view.rank + 0.1
  }

  mutating func put(_ view: View, _ photo: LeafPhoto) {
    let alike = kept.indices.filter { !kept[$0].view.differs(view) }
    if let same = alike.min(by: { (kept[$0].view.angle(view.pose) ?? 0) < (kept[$1].view.angle(view.pose) ?? 0) }) {
      kept.remove(at: same)
    } else if missing == 0, let weakest = kept.indices.min(by: { kept[$0].view.rank < kept[$1].view.rank }) {
      kept.remove(at: weakest)
    }
    kept.append((view, photo))
  }

  func others(_ best: Int?) -> [LeafPhoto] {
    kept.filter { $0.photo.time != best }.sorted { $0.view.rank > $1.view.rank }.map { $0.photo }
  }

  mutating func clear() { kept.removeAll() }
}

struct LeafInspection {
  let track: LeafTrack
  var collected = false, locked = false, small = false
  var attempted: Int?
  var partial = false, turned = false, suspicious = false

  private var turn: Int {
    if locked { return 0 }
    if collected { return suspicious ? 2 : 3 }
    return attempted == nil ? 1 : 4
  }

  private func before(_ other: Self) -> Bool {
    if turn != other.turn { return turn < other.turn }
    if small != other.small { return !small }
    if (attempted ?? 0) != (other.attempted ?? 0) { return (attempted ?? 0) < (other.attempted ?? 0) }
    return min(track.box.width, track.box.height) > min(other.track.box.width, other.track.box.height)
  }

  static func choose(_ options: [Self], now: Int, still: Bool = false) -> [LeafTrack] {
    let open = options.filter { !$0.collected }
    if still { return open.sorted { $0.before($1) }.prefix(12).map(\.track) }
    let fresh = open.filter { $0.locked || !$0.small || now - ($0.attempted ?? 0) >= 300 }
    let old = options.filter(\.collected)
    let sides = old.filter { $0.turned && now - ($0.attempted ?? 0) >= 200 }
    var chosen = (fresh + sides).sorted { $0.before($1) }.prefix(2).map(\.track)
    if chosen.count < 2 {
      let rest = old.filter { !$0.turned && now - ($0.attempted ?? 0) >= 700 }
      if let next = rest.min(by: { a, b in
        if a.locked != b.locked { return a.locked }
        if a.partial != b.partial { return a.partial }
        return (a.attempted ?? 0) < (b.attempted ?? 0)
      }) { chosen.append(next.track) }
    }
    return chosen
  }
}

struct LeafMark {
  private var sides = 0
  private var changed = 0.0

  mutating func scale(_ count: Int, at now: Double) -> Double {
    if count > sides { changed = now }
    sides = count
    let left = min(1, max(0, (now - changed) / 0.24)) - 1
    return max(0, 1 + (2.7 * left + 1.7) * left * left)
  }
}
