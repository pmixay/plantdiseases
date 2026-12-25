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
      a.valid, b.valid {
      return a.turn(to: b) >= 15 || abs(a.distance - b.distance) / b.distance >= 0.25
    }
    guard let hash, let other = old.hash else { return false }
    return (hash ^ other).nonzeroBitCount >= 10 && abs(Float(quality.side) / Float(old.quality.side) - 1) >= 0.15
  }
}

struct LeafPhoto: Codable {
  let id, time: Int
  let target: LiveBox
  let jpeg: Data
  /// Which part of the plant the leaf is in (`LeafBand`). Nil when unknown, as in older scans.
  var band: Int?
  /// Other sides in descending quality order. Older scans have only the main photo.
  var others: [LeafPhoto]?
  var count: Int { 1 + (others?.count ?? 0) }
  var usable: Bool { target.valid && (1...1048576).contains(jpeg.count) }
  /// One photo the server refuses would fail the whole pass.
  var sendable: Bool { target.valid && Self.accepted(jpeg) }

  /// The server's limits for one picture: 1 MiB, 48 to 1024 pixels a side.
  static func accepted(_ jpeg: Data) -> Bool {
    guard (1...1048576).contains(jpeg.count), let size = pixels(jpeg) else { return false }
    return min(size.width, size.height) >= 48 && max(size.width, size.height) <= 1024
  }

  /// The size in the frame header, found without decoding the picture.
  static func pixels(_ jpeg: Data) -> (width: Int, height: Int)? {
    jpeg.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> (width: Int, height: Int)? in
      func word(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
      guard b.count > 10, word(0) == 0xFFD8 else { return nil }
      var i = 2
      while i + 8 < b.count, b[i] == 0xFF {
        let marker = b[i + 1]
        if (0xC0...0xCF).contains(marker) && ![0xC4, 0xC8, 0xCC].contains(marker) {
          return (word(i + 7), word(i + 5))
        }
        i += marker == 0xFF ? 1 : 2 + word(i + 2)
      }
      return nil
    }
  }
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
  var risk: Float?
  private(set) var sides: LeafSides
  var partial: Bool { collected && sides.missing > 0 }
  var danger: Float { LeafLook.risk(fused) }

  var local: LeafMetrics.Local {
    LeafMetrics.Local(id: id, views: views, rank: rank, probabilities: fused, sides: sides.count)
  }

  func release() {
    photo = nil
    appearance = nil
    votes.removeAll()
    sides.clear()
    best = 0
    last = -1
    fused = [:]
    rank = .unclear
  }

  var position: LiveBox?
  var lastSeen = 0
  var world: LeafPoint?
  /// 2D: the leaf in the current picture, carried with the camera however far it goes, and in the
  /// last upright overview. Only an upright image places it (`LeafBand.upright`).
  var place, wide: LiveBox?
  /// AR: metres, upwards.
  private var heights = [Float]()
  private(set) var appearance: UInt64?
  private(set) var photo: LeafPhoto?
  private(set) var rank = Rank.unclear
  private(set) var fused = [String: Float]()
  private var votes = [LeafLook]()
  private var best: Float = 0
  private var last = -1
  private let temperature: Double
  var views: Int { votes.count }
  var collected: Bool { photo != nil }
  /// The median, since one depth reading can be of the floor behind a thin leaf.
  var height: Float? { heights.isEmpty ? nil : heights.sorted()[heights.count / 2] }

  init(_ id: Int, temperature: Double = 1, sides: Int = 1) {
    self.sides = LeafSides(sides)
    self.id = id
    self.temperature = temperature
  }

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
    let view = LeafSides.View(rank: score, pose: look.pose, hash: look.hash, size: look.quality.side)
    let better = !collected || score >= best + 0.1
    if better || sides.wants(view) {
      if let next = take(), next.usable, next.id == id, next.time == now {
        sides.put(view, next)
        if better {
          best = score
          photo = next
          if let hash = look.hash { appearance = hash }
        }
        let other = sides.others(photo?.time)
        photo?.others = other.isEmpty ? nil : other
      }
    }
    guard collected, clear, views < 4, votes.allSatisfy({ look.distinct(from: $0) }) else { return }
    votes.append(look)
    let weight = votes.reduce(Float(0)) { $0 + $1.quality.weight }
    for key in look.probabilities.keys {
      let sum = votes.reduce(Float(0)) { $0 + ($1.probabilities[key] ?? 0) * $1.quality.weight }
      fused[key] = sum / weight
    }
    if temperature != 1 {
      let soft = fused.mapValues { pow(Double($0), 1 / temperature) }
      let total = soft.values.reduce(0, +)
      fused = soft.mapValues { Float($0 / total) }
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

  func remember(_ track: LeafTrack, upright: Bool) {
    position = track.box
    if upright { place = track.box }
    lastSeen = track.seen
    world = track.world ?? world
  }

  /// A track without a new reading keeps its last place, which must not count again.
  func measure(_ track: LeafTrack) {
    guard let y = track.world?.y, y != heights.last, heights.count < 99 else { return }
    heights.append(y)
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
  var sides = 1
  var steps: Int { photos.count + photos.filter { $0.count >= sides }.count }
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
  private var upright = true
  private var aspect: Float = 1
  private var stillSince: Int?
  private var emptyStills = 0
  private let sides: Int
  private var reports = [LeafMetrics.Local]()
  private var judged = 0, swaps = 0

  func report(_ base: LeafMetrics) -> LeafMetrics {
    var copy = base
    copy.tracks = total
    copy.local = reports
    copy.sides_target = sides
    copy.judged_leaves = judged
    copy.swaps = swaps
    return copy
  }

  private var overviewRank: Float = 0
  private let temperature: Double
  private(set) var overview: Data?
  private(set) var outlines = [LiveBox]()
  private(set) var collected = [LeafEvidence]()
  private(set) var snapshot = LeafSnapshot()
  private(set) var locked: Int?
  var total: Int { tracker.total }
  var selected: [LeafPhoto] {
    zip(collected, bands).sorted { $0.0.precedes($1.0) }.compactMap { leaf, band in
      var photo = leaf.photo
      photo?.band = band
      return photo
    }
  }

  /// By height in space, or in 2D by the picture that knows more leaves: a quick swing loses the
  /// carried ones, and the overview need not show every leaf.
  private var bands: [Int?] {
    if plan.ar { return LeafBand.thirds(heights: collected.map(\.height)) }
    let carried = collected.map(\.place), wide = collected.map(\.wide)
    let more = carried.compactMap { $0 }.count >= wide.compactMap { $0 }.count ? carried : wide
    return LeafBand.thirds(more, aspect: aspect)
  }

  init(ar: Bool = false, temperature: Double = 1, sides: Int = 1) {
    self.sides = min(3, max(1, sides))
    self.temperature = temperature
    plan.ar = ar
  }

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
    // reappears next to this track, it must earn its own evidence, with
    // an ID of its own: this leaf keeps the one it was collected under.
    active = active.filter { $0.value !== leaf }
    active[track.id] = leaf
    if track.id == locked { leaf.chosen = true }
    leaf.remember(track, upright: upright)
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
             upright: Bool = true, aspect: Float = 1,
             poseOf: (LeafTrack) -> LeafPose? = { _ in nil }, locate: (LiveBox) -> LeafPoint? = { _ in nil },
             projects: (LeafPoint, LiveBox) -> Bool = { _, _ in false }) -> [LeafTrack] {
    guard !snapshot.complete, now > time else { return [] }
    time = now
    self.still = still
    self.upright = upright
    self.aspect = aspect
    tracks = tracker.update(boxes, at: now, shift: shift, locked: locked, locate: locate, projects: projects)
    let ids = tracker.activeIDs
    active = active.filter { ids.contains($0.key) }
    if let id = locked, active[id] == nil { locked = nil }
    for leaf in collected {
      if let box = leaf.position, let shift, now - leaf.lastSeen < 10000 {
        leaf.position = shift.apply(box)
      } else { leaf.position = nil }
      leaf.place = shift.flatMap { move in leaf.place.map(move.apply) }
    }
    appeared = false
    for t in tracks {
      if active[t.id] == nil {
        let id = reports.count + 1
        reports.append(LeafMetrics.Local(id: id, views: 0, rank: .unclear, probabilities: [:]))
        if let old = known(t) {
          bind(old, to: t)
          old.attempted = now
        } else {
          active[t.id] = LeafEvidence(id, temperature: temperature, sides: sides)
          appeared = true
        }
      }
      let leaf = active[t.id]!
      leaf.measure(t)
      leaf.sightings += still ? 2 : 1
      if leaf.collected { leaf.remember(t, upright: upright) }
    }
    let bands = still ? nil : spread()
    let room = plan.room(collected.count) > 0
    var options = [LeafInspection]()
    for t in tracks where t.box.whole() {
      let leaf = active[t.id]!
      if !leaf.collected && t.id != locked {
        guard leaf.sightings >= 2 else { continue }
        if !room || bands?.waits(t.id) == true {
          if let risk = leaf.risk {
            guard rival(risk) != nil else { continue }
          } else if leaf.refusals >= 2 { continue }
        }
      }
      options.append(LeafInspection(track: t, collected: leaf.collected, locked: t.id == locked,
        small: (leaf.quality?.side ?? 160) < 160, attempted: leaf.attempted, partial: leaf.partial,
        turned: leaf.partial && leaf.sides.turned(poseOf(t)), suspicious: leaf.rank == .suspicious))
    }
    slots = LeafInspection.choose(options, now: now, still: still)
    return slots
  }

  private var weakest: Int? {
    collected.indices.filter { !collected[$0].chosen }.min { collected[$0].danger < collected[$1].danger }
  }

  private func rival(_ risk: Float) -> Int? {
    guard let index = weakest, risk >= collected[index].danger + 0.3 else { return nil }
    return index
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
    var gained = false, sideTaken = false
    var candidates = [LeafTrack]()
    var sharpness: Float = 0
    for t in slots {
      guard let look = looks[t.id], let leaf = active[t.id] else { continue }
      leaf.attempted = time
      leaf.quality = still ? nil : look.quality
      guard look.quality.problem == nil else { continue }
      sharpness = max(sharpness, look.quality.weight)
      if look.accepted {
        if leaf.risk == nil { judged += 1 }
        leaf.risk = LeafLook.risk(look.probabilities)
      } else { leaf.refusals += 1 }
      if leaf.collected {
        let before = leaf.sides.count
        leaf.observe(look, at: time) { photo(leaf.id, t.box) }
        if leaf.sides.count > before { sideTaken = true }
        reports[leaf.id - 1] = leaf.local
      } else if look.accepted || still || leaf.refusals >= 2 { candidates.append(t) }
    }
    func take(_ t: LeafTrack, replacing index: Int? = nil) {
      guard collected.count < 8 || index != nil, let leaf = active[t.id], let look = looks[t.id] else { return }
      if recognize(t, appearance: look.hash) { return }
      leaf.observe(look, at: time) { photo(leaf.id, t.box) }
      guard leaf.collected else { return }
      leaf.chosen = t.id == locked
      leaf.remember(t, upright: upright)
      if let index {
        let old = collected[index]
        reports[old.id - 1].replaced = true
        reports[old.id - 1].sides = 0
        old.release()
        collected[index] = leaf
        swaps += 1
      } else { collected.append(leaf) }
      reports[leaf.id - 1] = leaf.local
      gained = true
    }
    func risk(_ t: LeafTrack) -> Float {
      guard let look = looks[t.id], look.accepted else { return -1 }
      return LeafLook.risk(look.probabilities)
    }
    if let tap = candidates.first(where: { $0.id == locked }) { take(tap, replacing: collected.count == 8 ? weakest : nil) }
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
    for t in rest {
      guard let index = rival(risk(t)) else { continue }
      take(t, replacing: plan.room(collected.count) <= reserved ? index : nil)
    }
    let rank = Float(tracks.filter { $0.box.whole(0.02) }.count) + sharpness * 0.5
    if sharpness > 0, overview == nil || rank > overviewRank + 0.25,
      let data = wide(), (1...1048576).contains(data.count) {
      overview = data
      overviewRank = rank
      outlines = tracks.map(\.box)
      if upright {
        for leaf in collected + active.values { leaf.wide = nil }
        for t in tracks { active[t.id]?.wide = t.box }
      }
    }
    let held = tracker.held(at: time).filter { t in !tracks.contains { active[$0.id] === active[t.id] } }
    let shown = (tracks + held).compactMap { t -> LeafSight? in
      guard let leaf = active[t.id] else { return nil }
      return LeafSight(track: t, collected: leaf.collected, locked: t.id == locked, problem: leaf.quality?.problem,
                       sides: leaf.sides.count, partial: leaf.partial, suspicious: leaf.rank == .suspicious)
    }
    let whole = shown.filter { $0.track.box.whole() }
    let counted = whole.filter { (active[$0.track.id]?.sightings ?? 0) >= 2 }
    let open = whole.filter { !$0.collected }
    let partial = collected.filter(\.partial).count
    let unseen = counted.filter { !$0.collected && $0.track.seen == time && active[$0.track.id]?.attempted == nil }.count
    var directions = snapshot.directions
    directions.observe(pose, visible: !tracks.isEmpty)
    // Without the missed ones: a leaf that was lost and found again would count as two.
    let together = counted.filter { $0.track.seen == time }.count
    plan.update(now: time, visible: shown.count, counted: together,
                open: counted.filter { !$0.collected }.count, collected: collected.count,
                rest: counted.count < whole.count || shown.contains { !$0.collected && !$0.track.box.whole() },
                appeared: appeared, gained: gained || sideTaken, partial: partial, unseen: unseen,
                tapped: shown.contains { $0.locked && !$0.collected },
                direction: tracks.isEmpty ? nil : directions.current)
    if still { emptyStills += 1; stillSince = nil }
    if gained { emptyStills = 0 }
    let wants = !plan.ar && canTakeStill && !plan.complete && plan.room(collected.count) > 0
      && emptyStills < 2 && !open.contains(where: \.locked) && open.filter { $0.problem == .closer }.count >= 3
    stillSince = wants ? (stillSince ?? time) : nil
    let targets = plan.room(collected.count) > 0 ? shown : shown.filter { $0.collected || $0.locked }
    var next = LeafAdvice.choose(targets.isEmpty ? shown : targets, still: wants && time - (stillSince ?? time) < 3000,
                                 move: plan.move(collected.count), patient: plan.idle < 5000,
                                 zoom: !plan.ar, held: advice.shown?.id, away: partial > 0)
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
    snapshot = LeafSnapshot(leaves: shown, advice: heldAdvice, goal: plan.goal, sides: sides, complete: plan.complete,
                            wantsStill: wants, photos: collected.compactMap(\.photo), directions: directions)
    return snapshot
  }
}
