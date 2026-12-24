import Foundation

extension LiveBox {
  var width: Float { right - left }
  var height: Float { bottom - top }
  var x: Float { (left + right) / 2 }
  var y: Float { (top + bottom) / 2 }
  var valid: Bool { left >= 0 && top >= 0 && right <= 1 && bottom <= 1 && width > 0 && height > 0 }
  func whole(_ margin: Float = 0.004) -> Bool {
    valid && left > margin && top > margin && right < 1 - margin && bottom < 1 - margin
  }
  func similar(_ b: Self) -> Bool {
    (0.7...1.43).contains(width / b.width) && (0.7...1.43).contains(height / b.height)
  }
  func contains(_ u: Float, _ v: Float, inset: Float = 0) -> Bool {
    abs(x - u) <= width * (0.5 - inset) && abs(y - v) <= height * (0.5 - inset)
  }

  func crop(_ w: Int, _ h: Int, margin: Float = 0) -> LiveRegion {
    let l = max(0, Int((left - margin * width) * Float(w)))
    let t = max(0, Int((top - margin * height) * Float(h)))
    let r = min(w, Int(ceil((right + margin * width) * Float(w))))
    let b = min(h, Int(ceil((bottom + margin * height) * Float(h))))
    return LiveRegion(x: l, y: t, width: r - l, height: b - t)
  }

  func relative(to r: LiveRegion, width: Int, height: Int) -> Self {
    func u(_ p: Float) -> Float { (p * Float(width) - Float(r.x)) / Float(r.width) }
    func v(_ p: Float) -> Float { (p * Float(height) - Float(r.y)) / Float(r.height) }
    return LiveBox(left: u(left), top: v(top), right: u(right), bottom: v(bottom), score: score)
  }
}

struct LeafShift: Equatable {
  var dx: Float = 0
  var dy: Float = 0
  var scale: Float = 1
  func apply(_ box: LiveBox) -> LiveBox {
    func u(_ value: Float) -> Float { 0.5 + (value - 0.5) * scale + dx }
    func v(_ value: Float) -> Float { 0.5 + (value - 0.5) * scale + dy }
    return LiveBox(left: u(box.left), top: v(box.top), right: u(box.right),
                   bottom: v(box.bottom), score: box.score)
  }
  func then(_ next: Self) -> Self {
    Self(dx: dx * next.scale + next.dx, dy: dy * next.scale + next.dy, scale: scale * next.scale)
  }
  func since(_ old: Self) -> Self {
    let ratio = scale / old.scale
    return Self(dx: dx - old.dx * ratio, dy: dy - old.dy * ratio, scale: ratio)
  }
}

typealias LeafPoint = SIMD3<Float>
func leafDistance(_ a: LeafPoint, _ b: LeafPoint) -> Float {
  let d = a - b
  return sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
}

struct LeafTrack {
  let id: Int
  var box: LiveBox
  let seen: Int
  var world: LeafPoint?
}

/// Only fresh detections can be inspected. Carry and prediction never alter the source observation.
struct LeafTracker {
  private struct Motion {
    var track: LeafTrack
    var vx: Float = 0
    var vy: Float = 0
    var stable = false
    var carried: LiveBox?
    var adrift = false
    func predicted(_ now: Int) -> LiveBox {
      let dt = Float(min(250, now - track.seen))
      return carried ?? LeafShift(dx: vx * dt, dy: vy * dt).apply(track.box)
    }
  }
  private struct Match {
    let id, index: Int
    let rank: Float
  }
  private var tracks = [Int: Motion]()
  private var last = -1
  private var consensus = false
  private(set) var total = 0
  var activeIDs: Set<Int> { Set(tracks.keys) }

  private func pan(_ boxes: [LiveBox]) -> LeafShift? {
    let previous = tracks.values.filter { $0.track.seen == last }.sorted { $0.track.id < $1.track.id }
    let count = min(previous.count, boxes.count)
    guard count >= 2 else { return nil }
    struct Bin {
      var source = -1
      var targets: UInt64 = 0
      var x: Float = 0
      var y: Float = 0
    }
    var bins = [Int: Bin]()
    for m in previous {
      let a = m.track.box
      for (i, b) in boxes.enumerated() where a.similar(b) {
        let x = b.x - a.x, y = b.y - a.y
        let u = Int(floor(x * 32 + 0.5)), v = Int(floor(y * 32 + 0.5))
        guard abs(u) <= 8, abs(v) <= 8 else { continue }
        let k = v * 17 + u
        var bin = bins[k] ?? Bin()
        let bit = UInt64(1) << i
        guard bin.source != m.track.id, bin.targets & bit == 0 else { continue }
        bin.source = m.track.id
        bin.targets |= bit
        bin.x += x
        bin.y += y
        bins[k] = bin
      }
    }
    guard let best = bins.max(by: { $0.value.targets.nonzeroBitCount < $1.value.targets.nonzeroBitCount })
    else { return nil }
    let n = best.value.targets.nonzeroBitCount
    guard n >= 2, n * 5 >= count, n != 2 || best.key != 0 || consensus,
      !bins.contains(where: { $0.key != best.key && $0.value.targets.nonzeroBitCount == n })
    else { return nil }
    return LeafShift(dx: best.value.x / Float(n), dy: best.value.y / Float(n))
  }

  mutating func update(_ input: [LiveBox], at now: Int, shift: LeafShift? = nil, locked: Int? = nil,
                       locate: (LiveBox) -> LeafPoint? = { _ in nil },
                       projects: (LeafPoint, LiveBox) -> Bool = { _, _ in false }) -> [LeafTrack] {
    guard now > last else { return [] }
    tracks = tracks.filter { id, m in
      now - m.track.seen < (m.stable ? 5000 : id == locked ? 1800 : 1000)
    }
    let boxes = input.prefix(64).filter { $0.valid && (0.15...1).contains($0.score) }
    let strong = boxes.filter { $0.score >= 0.5 }
    let move = shift ?? (now - last < 1000 ? pan(strong) : nil)
    consensus = shift == nil && move != nil
    if let move {
      for (id, m) in tracks { tracks[id]?.carried = move.apply(m.carried ?? m.track.box) }
    } else {
      for id in tracks.keys { tracks[id]?.adrift = true }
    }
    // The camera may have swung to the next leaf. The same place on screen proves nothing then,
    // and a new leaf must not take over the check mark and the photo of an old one.
    tracks = tracks.filter { id, m in
      !m.adrift || m.stable || id == locked || now - m.track.seen <= 250
    }
    let ids = tracks.keys.sorted()
    var created = [LeafTrack]()
    for high in [true, false] {
      let detections = high ? strong : boxes.filter { $0.score < 0.5 }
      if detections.isEmpty { continue }
      let points = detections.map(locate)
      var normal = [Match](), spatial = [Match](), recovery = [Match]()
      for id in ids {
        guard let m = tracks[id], m.track.seen != now else { continue }
        let stale = now - m.track.seen >= 1000
        if stale && !high { continue }
        let p = m.predicted(now)
        // Where the camera went is known, so a similar box farther away is another leaf.
        let reach: Float = m.carried != nil && !m.adrift ? 1 / 16 : 0.12
        for (i, b) in detections.enumerated() {
          let overlap = p.iou(b)
          if let a = m.track.world, let c = points[i] {
            let distance = leafDistance(a, c)
            if distance > 0.05 && (stale || overlap < 0.6) { continue }
            if high && m.stable && distance <= 0.025 && projects(a, b) {
              spatial.append(Match(id: id, index: i, rank: 2))
            }
          }
          if stale && m.stable { continue }
          let rank = max(overlap, m.carried == nil ? 0.8 * m.track.box.iou(b) : 0)
          if !stale && rank >= 0.25 {
            normal.append(Match(id: id, index: i, rank: rank))
          } else if high && p.similar(b) && (!stale || overlap >= 0.25)
            && abs(p.x - b.x) <= min(reach, p.width * 0.85)
            && abs(p.y - b.y) <= min(reach, p.height * 0.85) {
            recovery.append(Match(id: id, index: i, rank: 0))
          }
        }
      }
      func unique(_ matches: [Match]) -> [Match] {
        let sources = Dictionary(grouping: matches, by: \.id)
        let targets = Dictionary(grouping: matches, by: \.index)
        return matches.filter { sources[$0.id]?.count == 1 && targets[$0.index]?.count == 1 }
      }
      var used = Set<Int>()
      for pass in 0...1 {
        let choices = pass == 0 ? (normal + unique(spatial)).sorted { $0.rank > $1.rank }
          : unique(recovery.filter { !used.contains($0.index) && tracks[$0.id]?.track.seen != now })
        for match in choices {
          let i = match.index
          guard let old = tracks[match.id]?.track, old.seen != now, used.insert(i).inserted else { continue }
          let b = detections[i]
          var m = Motion(track: LeafTrack(id: old.id, box: b, seen: now, world: points[i] ?? old.world))
          if points[i] == nil { m.stable = tracks[old.id]?.stable == true }
          if let a = old.world, let c = points[i] { m.stable = leafDistance(a, c) <= 0.025 }
          let dt = Float(now - old.seen)
          if dt < 20 {
            m.vx = tracks[old.id]?.vx ?? 0
            m.vy = tracks[old.id]?.vy ?? 0
          } else if dt < 1000 {
            m.vx = (b.x - old.box.x) / dt
            m.vy = (b.y - old.box.y) / dt
          }
          tracks[old.id] = m
        }
      }
      if high {
        for (i, b) in detections.enumerated() where !used.contains(i) {
          total += 1
          created.append(LeafTrack(id: total, box: b, seen: now, world: points[i]))
        }
      }
    }
    for track in created { tracks[track.id] = Motion(track: track) }
    last = now
    return tracks.values.map(\.track).filter { $0.seen == now }.sorted { $0.id < $1.id }
  }

  func held(at now: Int) -> [LeafTrack] {
    tracks.values.compactMap { m -> LeafTrack? in
      guard last > m.track.seen, now - m.track.seen <= (m.adrift ? 250 : 600) else { return nil }
      var copy = m.track
      let b = m.carried ?? m.track.box
      copy.box = LiveBox(left: max(0, b.left), top: max(0, b.top), right: min(1, b.right),
                         bottom: min(1, b.bottom), score: b.score)
      guard copy.box.valid, copy.box.width * copy.box.height >= b.width * b.height / 2 else { return nil }
      return copy
    }.sorted { $0.id < $1.id }
  }
}
