import Foundation

struct LeafSpot {
  let x, y: Float
  let measured: Float?
  let guess: Float
}

/// Estimate only the ring centre. A rough distance must never establish leaf identity.
struct LeafCentring {
  private var since: Int?
  private var readyAt = 0
  private var retry = 0
  private var refineUntil: Int?

  mutating func due(_ now: Int, ready: Bool, centred: Bool) -> Bool {
    guard ready else {
      if now - readyAt > 400 { since = nil }
      return false
    }
    readyAt = now
    if since == nil { since = now }
    guard !centred || now < (refineUntil ?? 0), now - (since ?? now) >= 1000, now >= retry else { return false }
    retry = now + 250
    return true
  }

  mutating func choose(_ spots: [LeafSpot], at now: Int, asked: Bool = false) -> LeafPoint? {
    guard !spots.isEmpty else { return nil }
    let depths = spots.compactMap(\.measured)
    let waited = refineUntil == nil && now - (since ?? now) >= 2500
    guard asked || depths.count >= min(2, spots.count) || waited else { return nil }
    refineUntil = depths.isEmpty ? now + 10000 : nil
    func median(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
    return LeafPoint(median(spots.map(\.x)), median(spots.map(\.y)),
                     median(depths.isEmpty ? spots.map(\.guess) : depths))
  }
}

struct LeafPose {
  let angle, distance: Float
  var relativeToLeaf = false
  var elevation: Float = 0

  /// Degrees between the two lines of sight. Above a leaf the angle around it alone jumps with
  /// every tremor of the hand.
  func turn(to other: Self) -> Float {
    let round = Double(angle - other.angle) * .pi / 180
    let here = Double(elevation) * .pi / 180, there = Double(other.elevation) * .pi / 180
    let cosine = sin(here) * sin(there) + cos(here) * cos(there) * cos(round)
    return Float(acos(min(1, max(-1, cosine))) * 180 / .pi)
  }

  var valid: Bool { angle.isFinite && elevation.isFinite && distance.isFinite && distance > 0 }

  static func from(_ centre: LeafPoint, camera: LeafPoint, relativeToLeaf: Bool = false) -> Self? {
    let d = camera - centre
    let radius = hypot(d.x, d.z)
    let distance = hypot(radius, d.y)
    guard distance.isFinite, distance > 0 else { return nil }
    // A view from above a known leaf is useful even when it gives no direction around the plant.
    let elevation = atan2(d.y, radius) * 180 / Float.pi
    if !relativeToLeaf && (!(0.12...4).contains(radius) || abs(elevation) > 70) { return nil }
    let degrees = atan2(d.x, -d.z) * 180 / Float.pi
    return Self(angle: degrees < 0 ? degrees + 360 : degrees, distance: distance,
                relativeToLeaf: relativeToLeaf, elevation: elevation)
  }
}

struct LeafDirections {
  private(set) var covered = Set<Int>()
  private(set) var current: Int?
  private(set) var target: Int?
  private(set) var left = false

  mutating func observe(_ pose: LeafPose?, visible: Bool) {
    guard let angle = pose?.angle, angle.isFinite else { current = nil; return }
    let here = min(11, max(0, Int(angle / 30)))
    current = here
    if visible { covered.insert(here) }
    func turn(_ sector: Int) -> Float {
      (Float(sector * 30 + 15) - angle + 540).truncatingRemainder(dividingBy: 360) - 180
    }
    let available = (0..<12).filter { !covered.contains($0) }
    guard let best = available.min(by: { abs(turn($0)) < abs(turn($1)) }) else { target = nil; return }
    if let old = target, available.contains(old), abs(turn(old)) - abs(turn(best)) <= 20 {
      left = turn(old) > 0
    } else {
      target = best
      left = turn(best) > 0
    }
  }
}

struct LeafPlan {
  private var peaks = [(time: Int, count: Int)]()
  private var most = 0
  private var first: Int?
  private var seen: Int?
  private var updated: Int?
  private var changed = 0
  private var reached = false
  private var stays = false
  private var directions = Set<Int>()
  private(set) var goal = 0
  private(set) var complete = false
  private(set) var idle = 0
  var ar = false

  private var around: Bool { !ar || stays || goal < 8 || directions.count >= 3 }

  mutating func resetDirections() {
    directions.removeAll()
    stays = false
    idle = 0
  }

  func room(_ count: Int) -> Int {
    max(0, (around ? 8 : directions.count == 2 ? 6 : 4) - count)
  }
  func move(_ count: Int) -> Bool { !around && room(count) == 0 }

  mutating func update(now: Int, visible: Int, counted: Int, open: Int, collected: Int,
                       rest: Bool = false, appeared: Bool = false, gained: Bool = false,
                       partial: Int = 0, unseen: Int = 0, tapped: Bool = false, direction: Int? = nil) {
    let step = min(500, max(0, now - (updated ?? now)))
    updated = now
    let returned = visible > 0 && (seen == nil || now - (seen ?? now) >= 600)
    var turned = false
    if visible > 0 {
      idle = now - (seen ?? now) >= 2000 ? 0 : idle + step
      seen = now
      if first == nil { first = now }
      if let direction { turned = directions.insert(direction).inserted }
    }
    let progress = gained || (turned && collected > 0)
    if progress { idle = 0 }
    if progress || appeared || returned { changed = now }

    let count = max(counted, open > 0 ? collected + 1 : min(visible, 1))
    peaks.removeAll { now - $0.time >= 3000 || $0.count <= count }
    peaks.append((now, count))
    most = max(most, counted)
    // A plant with three or more leaves is never judged on one or two of them by itself.
    let floor = most >= 3 ? 3 : min(most, 1)
    goal = min(8, max(peaks[0].count, collected, floor))
    if idle >= 6000 && move(collected) { stays = true }
    guard !complete, visible > 0, collected > 0 else { return }
    let full = collected == 8
    let waiting = !full && open > 0
    reached = full || (collected >= goal && !waiting && !rest && (reached || progress))
    let settled = full || now - (first ?? now) >= 3000
    guard collected >= floor else { return }
    complete = idle >= (tapped ? 25000 : 10000)
      || (around && !waiting && partial == 0 && unseen == 0
          && ((reached && settled && goal >= 3) || now - changed >= 4000))
  }
}

struct LeafSpread {
  let thirds: [Int: Int]
  private var taken = [0, 0, 0]
  private var waiting: Set<Int>

  init(_ tracks: [LeafTrack], collected: Set<Int>, waiting: Set<Int>) {
    self.waiting = waiting
    let xs = tracks.map(\.box.x), ys = tracks.map(\.box.y)
    let l = xs.min() ?? 0, t = ys.min() ?? 0
    let w = (xs.max() ?? 0) - l, h = (ys.max() ?? 0) - t
    thirds = Dictionary(uniqueKeysWithValues: tracks.map { leaf -> (Int, Int) in
      let f = h >= 0.05 ? (leaf.box.y - t) / h : w >= 0.05 ? (leaf.box.x - l) / w : 0
      return (leaf.id, min(2, max(0, Int(3 * f))))
    })
    for id in collected { if let i = thirds[id] { taken[i] += 1 } }
  }

  func waits(_ id: Int) -> Bool {
    guard let i = thirds[id], taken[i] >= 4 else { return false }
    return waiting.contains { other in
      guard let j = thirds[other] else { return false }
      return i != j && taken[j] < 4
    }
  }

  mutating func tried(_ id: Int, collected: Bool) {
    waiting.remove(id)
    if collected, let i = thirds[id] { taken[i] += 1 }
  }
}

enum LeafHint: Equatable {
  case find, closer, zoom, steady, hold, still, angle, fit, dark, glare, keep, more, move, done
  case left, right, tracking, range, aim, moveAside, goBack
}

struct LeafQuality {
  let side: Int
  let variance: Double
  let exposure: Float

  var problem: LeafHint? {
    if !exposure.isFinite || exposure < 45 / Float(255) { return .dark }
    if exposure > 225 / Float(255) { return .glare }
    if side < 160 { return .closer }
    if !variance.isFinite || variance < 50 { return .steady }
    return nil
  }
  var weight: Float {
    guard problem == nil else { return 0 }
    return min(Float(side) / 320, 1) * min(Float(sqrt(variance / 200)), 1) * (1 - abs(exposure - 0.5))
  }
}

extension LeafQuality {
  /// The size a crop is measured in. A crop too small to judge needs only its brightness.
  static func view(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
    let factor = min(1, (min(width, height) < 160 ? 32.0 : 320.0) / Double(max(width, height)))
    return (max(1, Int(Double(width) * factor)), max(1, Int(Double(height) * factor)))
  }

  /// The server's blur statistic over a crop of `side` camera pixels, shrunk to `view`.
  init(_ luma: [UInt8], width w: Int, height h: Int, side: Int) {
    var light = 0, sum = 0, squares = 0
    for i in 0..<(w*h) { light += Int(luma[i]) }
    if side >= 160 {
      for y in 1..<(h-1) {
        for x in 1..<(w-1) {
          let i = y*w+x
          let v = Int(luma[i-w]) + Int(luma[i+w]) + Int(luma[i-1]) + Int(luma[i+1]) - 4 * Int(luma[i])
          sum += v
          squares += v * v
        }
      }
    }
    let n = Double(max(1, (w-2)*(h-2)))
    self.init(side: side, variance: Double(squares) / n - pow(Double(sum) / n, 2),
              exposure: Float(light) / Float(w*h*255))
  }
}

struct LeafSight {
  let track: LeafTrack
  let collected, locked: Bool
  var problem: LeafHint?
  var sides = 0
  var partial = false
  var suspicious = false
  var size: Float { min(track.box.width, track.box.height) }
}

struct LeafAdvice: Equatable {
  let hint: LeafHint
  var id: Int?

  static func choose(_ leaves: [LeafSight], still: Bool, move: Bool, patient: Bool, zoom: Bool,
                     held: Int?, away: Bool = false) -> Self {
    func insist(_ problem: LeafHint) -> LeafHint {
      if !patient && problem == .steady { return .angle }
      if !patient && problem == .closer && zoom { return .zoom }
      return problem
    }
    func preferred(_ group: [LeafSight]) -> LeafSight? {
      group.first { $0.track.id == held } ?? group.max { $0.size < $1.size }
    }
    let open = leaves.filter { !$0.collected }
    if let tap = open.first(where: \.locked) {
      return Self(hint: tap.track.box.whole() ? insist(tap.problem ?? .hold) : .fit, id: tap.track.id)
    }
    if leaves.isEmpty { return Self(hint: .find) }
    if move { return Self(hint: .move) }
    if still { return Self(hint: .still) }
    let whole = open.filter { $0.track.box.whole() }
    if whole.contains(where: { $0.problem == nil }) { return Self(hint: .keep) }
    let partial = leaves.filter(\.partial)
    if partial.count >= whole.count, let target = partial.max(by: { a, b in
      if a.locked != b.locked { return b.locked }
      if a.suspicious != b.suspicious { return b.suspicious }
      if (a.track.id == held) != (b.track.id == held) { return b.track.id == held }
      return a.size < b.size
    }) {
      return Self(hint: .moveAside, id: target.track.id)
    }
    if !whole.isEmpty {
      var best = [LeafSight]()
      for leaf in whole {
        let group = whole.filter { $0.problem == leaf.problem }
        if group.count > best.count || (group.count == best.count &&
          (group.map(\.size).max() ?? 0) > (best.map(\.size).max() ?? 0)) { best = group }
      }
      return Self(hint: insist(best.first?.problem ?? .keep), id: preferred(best)?.track.id)
    }
    if away { return Self(hint: .goBack) }
    if open.count == leaves.count { return Self(hint: .fit, id: preferred(open)?.track.id) }
    return Self(hint: .more)
  }
}

struct LeafAdviceHold {
  private var since = 0
  private(set) var shown: LeafAdvice?
  mutating func next(_ wanted: LeafAdvice, at now: Int, urgent: Bool = false) -> LeafAdvice {
    if let shown, !urgent, now - since < 1200 { return shown }
    if shown?.hint != wanted.hint { since = now }
    shown = wanted
    return wanted
  }
}
