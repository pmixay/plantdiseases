import Foundation

struct LeafLook {
  let quality: LeafQuality
  var probabilities: [String: Float] = [:]
  var abstained = true
  var hash: UInt64?
  var pose: LeafPose?

  var accepted: Bool {
    let p = probabilities
    guard !abstained, quality.problem == nil, !p.isEmpty,
      p.allSatisfy({ !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (0...1).contains($0.value) }),
      abs(p.values.reduce(0, +) - 1) <= 0.0001 else { return false }
    return (p.values.max() ?? 0) > max(p["unknown"] ?? 0, p["not_a_plant"] ?? 0)
  }

  static func risk(_ probabilities: [String: Float]) -> Float {
    probabilities.filter { !["not_a_plant", "healthy", "unknown"].contains($0.key) }.values.max() ?? 0
  }

  func distinct(from old: Self) -> Bool {
    if let a = pose, let b = old.pose, a.relativeToLeaf == b.relativeToLeaf,
      a.angle.isFinite, b.angle.isFinite, a.distance.isFinite, b.distance.isFinite,
      a.distance > 0, b.distance > 0 {
      let d = abs(a.angle - b.angle).truncatingRemainder(dividingBy: 360)
      return min(d, 360 - d) >= 15 || abs(a.distance - b.distance) / b.distance >= 0.25
    }
    guard let hash, let other = old.hash else { return false }
    return (hash ^ other).nonzeroBitCount >= 10 && abs(Float(quality.side) / Float(old.quality.side) - 1) >= 0.15
  }
}

struct LeafPhoto: Codable {
  let id, time: Int
  let target: LiveBox
  let jpeg: Data
  var usable: Bool { target.valid && (1...1048576).contains(jpeg.count) }
}

/// The local rank is deliberately incapable of representing confirmed disease.
final class LeafEvidence {
  enum Rank: String, Codable { case unclear, seen, healthy, suspicious }
  let id: Int
  var sightings = 0
  var attempted: Int?
  var quality: LeafQuality?
  var refusals = 0
  var chosen = false
  var position: LiveBox?
  var lastSeen = 0
  var world: LeafPoint?
  private(set) var appearance: UInt64?
  private(set) var photo: LeafPhoto?
  private(set) var rank = Rank.unclear
  private(set) var fused = [String: Float]()
  private var votes = [LeafLook]()
  private var best: Float = 0
  private var last = -1
  var views: Int { votes.count }
  var collected: Bool { photo != nil }

  init(_ id: Int) { self.id = id }

  func precedes(_ other: LeafEvidence) -> Bool {
    if chosen != other.chosen { return chosen }
    if (rank == .suspicious) != (other.rank == .suspicious) { return rank == .suspicious }
    let a = LeafLook.risk(fused), b = LeafLook.risk(other.fused)
    if a != b { return a > b }
    if views != other.views { return views > other.views }
    return id < other.id
  }

  func observe(_ look: LeafLook, at now: Int, take: () -> LeafPhoto?) {
    guard now > last, look.quality.problem == nil else { return }
    last = now
    let clear = look.accepted && (votes.isEmpty || Set(look.probabilities.keys) == Set(fused.keys))
    let score = look.quality.weight + (clear ? 1 : 0)
    if !collected || score >= best + 0.1 {
      if let next = take(), next.usable, next.id == id, next.time == now {
        best = score
        photo = next
        if let hash = look.hash { appearance = hash }
      }
    }
    guard collected, clear, views < 4, votes.allSatisfy({ look.distinct(from: $0) }) else { return }
    votes.append(look)
    let weight = votes.reduce(Float(0)) { $0 + $1.quality.weight }
    for key in look.probabilities.keys {
      let sum = votes.reduce(Float(0)) { $0 + ($1.probabilities[key] ?? 0) * $1.quality.weight }
      fused[key] = sum / weight
    }
    let healthy = fused["healthy"] ?? 0
    let alternative = fused.filter { $0.key != "healthy" }.values.max() ?? 0
    if alternative >= 0.12 || votes.contains(where: { ($0.probabilities["healthy"] ?? 0) <= 0.5 }) {
      rank = .suspicious
    } else if views >= 2 && healthy >= (rank == .healthy ? 0.8 : 0.9) {
      rank = .healthy
    } else if views == 4 || healthy < (rank == .suspicious ? 0.85 : 0.75) {
      rank = .suspicious
    } else { rank = .seen }
  }

  func remember(_ track: LeafTrack) {
    position = track.box
    lastSeen = track.seen
    world = track.world ?? world
  }

  func matches(_ track: LeafTrack, hash: UInt64? = nil) -> Bool {
    if let hash {
      guard track.world == nil || world == nil, let appearance else { return false }
      return (hash ^ appearance).nonzeroBitCount <= 6
    }
    if let a = track.world, let world { return leafDistance(a, world) <= 0.04 }
    guard let position else { return false }
    return position.similar(track.box) && position.iou(track.box) >= 0.4
  }
}

struct LeafSnapshot {
  var leaves = [LeafSight]()
  var advice = LeafAdvice(hint: .find)
  var goal = 0
  var complete = false
  var wantsStill = false
  var photos = [LeafPhoto]()
  var directions = LeafDirections()
}

/// Single worker. begin chooses actual crops, finish consumes only observations from that frame.
final class LeafPass {
  private var tracker = LeafTracker()
  private var active = [Int: LeafEvidence]()
  private var plan = LeafPlan()
  private var advice = LeafAdviceHold()
  private var lastLock: Int?
  private var tracks = [LeafTrack]()
  private var slots = [LeafTrack]()
  private var time = -1
  private var appeared = false
  private var still = false
  private var stillSince: Int?
  private var emptyStills = 0
  private var overviewRank: Float = 0
  private(set) var overview: Data?
  private(set) var outlines = [LiveBox]()
  private(set) var collected = [LeafEvidence]()
  private(set) var snapshot = LeafSnapshot()
  private(set) var locked: Int?
  var total: Int { tracker.total }
  var selected: [LeafPhoto] { collected.sorted { $0.precedes($1) }.compactMap(\.photo) }

  init(ar: Bool = false) { plan.ar = ar }

  func centreAgain() {
    plan.resetDirections()
    snapshot.directions = LeafDirections()
  }

  func tap(_ id: Int?) {
    locked = id == locked ? nil : id
    if let locked, let leaf = active[locked], leaf.collected { leaf.chosen = true }
  }

  private func known(_ track: LeafTrack, hash: UInt64? = nil) -> LeafEvidence? {
    collected.first { leaf in
      !tracks.contains(where: { active[$0.id] === leaf }) && leaf.matches(track, hash: hash)
    }
  }

  private func bind(_ leaf: LeafEvidence, to track: LeafTrack) {
    // The tracker can still hold the old ID after a jump. If it later
    // reappears next to this track, it must earn its own evidence.
    active = active.filter { $0.value !== leaf }
    active[track.id] = leaf
    if track.id == locked { leaf.chosen = true }
    leaf.remember(track)
  }

  /// The quality pass already computed these bits. Resolve an appearance-only
  /// return before spending a classification on what looks like a new leaf.
  func recognize(_ track: LeafTrack, appearance: UInt64?) -> Bool {
    guard let appearance, active[track.id]?.collected == false,
      let old = known(track, hash: appearance) else { return false }
    bind(old, to: track)
    old.attempted = time
    return true
  }

  func begin(_ boxes: [LiveBox], at now: Int, shift: LeafShift? = nil, still: Bool = false,
             locate: (LiveBox) -> LeafPoint? = { _ in nil },
             projects: (LeafPoint, LiveBox) -> Bool = { _, _ in false }) -> [LeafTrack] {
    guard !snapshot.complete, now > time else { return [] }
    time = now
    self.still = still
    tracks = tracker.update(boxes, at: now, shift: shift, locked: locked, locate: locate, projects: projects)
    let ids = tracker.activeIDs
    active = active.filter { ids.contains($0.key) }
    if let id = locked, active[id] == nil { locked = nil }
    for leaf in collected {
      if let box = leaf.position, let shift, now - leaf.lastSeen < 10000 {
        leaf.position = shift.apply(box)
      } else { leaf.position = nil }
    }
    appeared = false
    for t in tracks {
      if active[t.id] == nil {
        if let old = known(t) {
          bind(old, to: t)
          old.attempted = now
        } else { active[t.id] = LeafEvidence(t.id); appeared = true }
      }
      let leaf = active[t.id]!
      leaf.sightings += still ? 2 : 1
      if leaf.collected { leaf.remember(t) }
    }
    let bands = still ? nil : spread()
    var open = [LeafTrack](), improve = [LeafTrack]()
    for t in tracks where t.box.whole() {
      let leaf = active[t.id]!
      if leaf.collected {
        if !still && now - (leaf.attempted ?? 0) >= 700 { improve.append(t) }
      } else if t.id == locked || (plan.room(collected.count) > 0 && leaf.sightings >= 2 && bands?.waits(t.id) != true) {
        if still || t.id == locked || (leaf.quality?.side ?? 160) >= 160 || now - (leaf.attempted ?? 0) >= 300 {
          open.append(t)
        }
      }
    }
    func order(_ a: LeafTrack, _ b: LeafTrack) -> Bool {
      if a.id == locked || b.id == locked { return a.id == locked && b.id != locked }
      let x = active[a.id]!, y = active[b.id]!
      if (x.attempted == nil) != (y.attempted == nil) { return x.attempted == nil }
      let small = (x.quality?.side ?? 160) < 160
      if small != ((y.quality?.side ?? 160) < 160) { return !small }
      if x.attempted != y.attempted { return (x.attempted ?? 0) < (y.attempted ?? 0) }
      return min(a.box.width, a.box.height) > min(b.box.width, b.box.height)
    }
    slots = Array(open.sorted(by: order).prefix(still ? 12 : 2))
    let better = improve.min { a, b in
      if a.id == locked || b.id == locked { return a.id == locked && b.id != locked }
      return (active[a.id]?.attempted ?? 0) < (active[b.id]?.attempted ?? 0)
    }
    if slots.count < 2, let better { slots.append(better) }
    return slots
  }

  private func spread(waiting: Set<Int>? = nil) -> LeafSpread? {
    guard !plan.ar, plan.goal == 8 else { return nil }
    let taken = Set(tracks.filter { active[$0.id]?.collected == true }.map(\.id))
    let open = waiting ?? Set(tracks.filter {
      !taken.contains($0.id) && active[$0.id]?.quality?.problem == nil && $0.box.whole()
    }.map(\.id))
    return LeafSpread(tracks, collected: taken, waiting: open)
  }

  @discardableResult
  func finish(_ looks: [Int: LeafLook], pose: LeafPose? = nil, tracking: Bool = true,
              centred: Bool = false, canTakeStill: Bool = true, exposure: Float = 0.5,
              photo: (Int, LiveBox) -> LeafPhoto?, wide: () -> Data?) -> LeafSnapshot {
    guard !snapshot.complete else { return snapshot }
    let before = collected.count
    var candidates = [LeafTrack]()
    var sharpness: Float = 0
    for t in slots {
      guard let look = looks[t.id], let leaf = active[t.id] else { continue }
      leaf.attempted = time
      leaf.quality = still ? nil : look.quality
      guard look.quality.problem == nil else { continue }
      sharpness = max(sharpness, look.quality.weight)
      if !look.accepted { leaf.refusals += 1 }
      if leaf.collected {
        leaf.observe(look, at: time) { photo(leaf.id, t.box) }
      } else if look.accepted || still || leaf.refusals >= 2 { candidates.append(t) }
    }
    func take(_ t: LeafTrack) {
      guard collected.count < 8, let leaf = active[t.id], let look = looks[t.id] else { return }
      if recognize(t, appearance: look.hash) { return }
      leaf.observe(look, at: time) { photo(leaf.id, t.box) }
      if leaf.collected {
        leaf.chosen = t.id == locked
        leaf.remember(t)
        collected.append(leaf)
      }
    }
    func risk(_ t: LeafTrack) -> Float {
      guard let look = looks[t.id], look.accepted else { return -1 }
      return LeafLook.risk(look.probabilities)
    }
    if let tap = candidates.first(where: { $0.id == locked }) { take(tap) }
    let reserved = tracks.contains { $0.id == locked && active[$0.id]?.collected == false } ? 1 : 0
    var rest = candidates.filter { $0.id != locked }.sorted { risk($0) > risk($1) }
    var bands = spread(waiting: still ? Set(rest.map(\.id)) : nil)
    for _ in 0..<2 {
      rest = rest.filter { t in
        if plan.room(collected.count) <= reserved || bands?.waits(t.id) == true { return true }
        take(t)
        bands?.tried(t.id, collected: active[t.id]?.collected == true)
        return false
      }
    }
    let rank = Float(tracks.filter { $0.box.whole(0.02) }.count) + sharpness * 0.5
    if sharpness > 0, overview == nil || rank > overviewRank + 0.25,
      let data = wide(), (1...1048576).contains(data.count) {
      overview = data
      overviewRank = rank
      outlines = tracks.map(\.box)
    }
    let held = tracker.held(at: time).filter { t in !tracks.contains { active[$0.id] === active[t.id] } }
    let shown = (tracks + held).compactMap { t -> LeafSight? in
      guard let leaf = active[t.id] else { return nil }
      return LeafSight(track: t, collected: leaf.collected, locked: t.id == locked, problem: leaf.quality?.problem)
    }
    let whole = shown.filter { $0.track.box.whole() }
    let counted = whole.filter { (active[$0.track.id]?.sightings ?? 0) >= 2 }
    let open = whole.filter { !$0.collected }
    let gained = before < collected.count
    var directions = snapshot.directions
    directions.observe(pose, visible: !tracks.isEmpty)
    // Without the missed ones: a leaf that was lost and found again would count as two.
    let together = counted.filter { $0.track.seen == time }.count
    plan.update(now: time, visible: shown.count, counted: together,
                open: counted.filter { !$0.collected }.count, collected: collected.count,
                rest: counted.count < whole.count || shown.contains { !$0.collected && !$0.track.box.whole() },
                appeared: appeared, gained: gained, tapped: shown.contains { $0.locked && !$0.collected },
                direction: tracks.isEmpty ? nil : directions.current)
    if still { emptyStills += 1; stillSince = nil }
    if gained { emptyStills = 0 }
    let wants = !plan.ar && canTakeStill && !plan.complete && plan.room(collected.count) > 0
      && emptyStills < 2 && !open.contains(where: \.locked) && open.filter { $0.problem == .closer }.count >= 3
    stillSince = wants ? (stillSince ?? time) : nil
    var next = LeafAdvice.choose(shown, still: wants && time - (stillSince ?? time) < 3000,
                                 move: plan.move(collected.count), patient: plan.idle < 5000,
                                 zoom: !plan.ar, held: advice.shown?.id)
    if shown.isEmpty {
      let light = LeafQuality(side: 160, variance: 50, exposure: exposure)
      if let problem = light.problem { next = LeafAdvice(hint: problem) }
    }
    if plan.ar {
      if !tracking { next = LeafAdvice(hint: .tracking) }
      else if !centred && !shown.isEmpty { next = LeafAdvice(hint: .aim) }
      else if centred && pose == nil { next = LeafAdvice(hint: .range) }
      else if next.hint == .move { next = LeafAdvice(hint: directions.left ? .left : .right) }
    }
    if plan.complete { next = LeafAdvice(hint: .done) }
    let heldAdvice = advice.next(next, at: time, urgent: plan.complete || locked != lastLock)
    lastLock = locked
    snapshot = LeafSnapshot(leaves: shown, advice: heldAdvice, goal: plan.goal, complete: plan.complete,
                            wantsStill: wants, photos: collected.compactMap(\.photo), directions: directions)
    return snapshot
  }
}
