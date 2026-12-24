import Foundation

// How many leaves a pass wants and which ones get the next look (Android's `ScanPlan` and
// `InspectionSlots`).

enum ScanType: String, Codable {
  case leafByLeaf = "LEAF_BY_LEAF"
  case sample = "SAMPLE"
}

/// A short peak survives missed tiles without ever adding detections from different frames.
struct ScanPlan {
  private struct Count {
    let time: Int
    var visible: Int
  }

  private var peaks = [Count]()
  private var denseAt: Int?
  private var credited = 0
  private(set) var type = ScanType.leafByLeaf

  var estimate: Int { peaks.first?.visible ?? 0 }

  /// A sample wants a fixed number of leaves. A plant that keeps showing a few less than that has
  /// no more, so the goal follows it. Even fewer mean a close look at a part of a larger plant.
  var target: Int {
    if type == .leafByLeaf { return estimate }
    if estimate > LiveTuning.DENSE_EXIT {
      return max(min(credited, LiveTuning.SAMPLE_SIZE), min(estimate, LiveTuning.SAMPLE_SIZE))
    }
    return LiveTuning.SAMPLE_SIZE
  }

  /// `visible` counts the leaves in view that can be judged, `sampled` the credited ones.
  mutating func update(_ now: Int, visible: Int, sampled: Int) {
    while let first = peaks.first, now - first.time >= LiveTuning.DENSE_WINDOW_MS {
      peaks.removeFirst()
    }
    while let last = peaks.last, last.visible <= visible { peaks.removeLast() }
    peaks.append(Count(time: now, visible: visible))
    credited = sampled
    if visible >= LiveTuning.DENSE_LEAVES {
      // One spike of duplicates is not a dense plant. A second dense view confirms it.
      if let denseAt, now - denseAt < LiveTuning.DENSE_WINDOW_MS { type = .sample }
      denseAt = now
    }
    if sampled == 0 && estimate <= LiveTuning.DENSE_EXIT { type = .leafByLeaf }
  }

  /// The pass gave up on one of the counted leaves. The goal must not wait for the peak to age.
  mutating func skipped() {
    for i in peaks.indices { peaks[i].visible = max(0, peaks[i].visible - 1) }
  }
}

/// Thirds of the plant from top to bottom. In 2D they come from the leaves seen together, in AR
/// from the heights of leaves with a repeated depth reading.
struct LeafBands {
  /// A share of the frame height in 2D, metres in AR.
  static let minSpan: Float = 0.05
  private static let memoryMs = 5_000
  private static let trimFrom = 5

  private var heights = [Int: (y: Float, seenMs: Int)]()
  private var ar = false
  private var top: Float = 0
  private var span: Float = 0

  /// `tracks` are the leaves in view that can be judged. A pot below them must not move the
  /// thirds.
  mutating func update(_ tracks: [LeafTrack], _ now: Int, ar: Bool) {
    self.ar = ar
    span = 0
    if ar { return measure(tracks, now) }
    let centers = tracks.map(\.box.centerY)
    guard let first = centers.min(), let last = centers.max() else { return }
    top = first
    span = last - top
  }

  /// One wrong reading or a leaf of a plant on the floor cannot stretch the range: drop both
  /// ends, and forget.
  private mutating func measure(_ tracks: [LeafTrack], _ now: Int) {
    for track in tracks where track.stableDepth {
      if let world = track.world { heights[track.id] = (world.y, now) }
    }
    heights = heights.filter { now - $0.value.seenMs < Self.memoryMs }
    if heights.isEmpty { return }
    let sorted = heights.values.map(\.y).sorted()
    let drop = sorted.count >= Self.trimFrom ? 1 : 0
    top = sorted[sorted.count - 1 - drop]
    span = top - sorted[drop]
  }

  /// 0 upper, 1 middle, 2 lower. Nil when the leaves lie too close together to tell.
  func of(_ track: LeafTrack) -> Int? {
    if span < Self.minSpan { return nil }
    if !ar { return Self.third(track.box.centerY - top, span) }
    return track.world.map { Self.third(top - $0.y, span) }
  }

  static func third(_ offset: Float, _ span: Float) -> Int {
    min(max(Int(3 * offset / span), 0), 2)
  }
}

/// A camera sector and a leaf height are different observations. Neither leaves the phone.
struct SampleRegion: Hashable {
  var band: Int?
  var sector: Int?

  var angle: Int? { sector.map { $0 % ArCoverageGrid.defaultAzimuthSectors } }
}

/// The sample is bounded even when tracks expire. Credit the settling frame or an approved tap
/// capture.
final class SampleSpread {
  private static let pairSize = 2
  private static let maxPerBand = LiveTuning.SAMPLE_SIZE / 2
  /// As many as let the least number of angles fill the sample.
  private static let maxPerAngle =
    (LiveTuning.SAMPLE_SIZE + LiveTuning.AR_MIN_ANGLES - 1) / LiveTuning.AR_MIN_ANGLES

  private var samples = Set<Int>()
  private var times = [Int]()
  private var byBand = [0, 0, 0]
  private var byAngle = [Int](repeating: 0, count: ArCoverageGrid.defaultAzimuthSectors)
  private var waiting = [false, false, false]
  private var horizontal = false
  private var left: Float = 0
  private var width: Float = 0

  var size: Int { samples.count }

  func contains(_ id: Int) -> Bool { samples.contains(id) }

  /// Regions of the leaves in view that can be judged, for this update only.
  func regions(_ tracks: [LeafTrack], _ sector: Int?, _ bands: LeafBands) -> [Int: SampleRegion] {
    waiting = [false, false, false]
    guard let first = tracks.first else { return [:] }
    if sector == nil {
      // Use the detected extent, even on an off-centre plant. For a flat row use left to right.
      let centers = tracks.map(\.box.centerX)
      left = centers.min() ?? 0
      width = (centers.max() ?? 0) - left
      if size == 0 { horizontal = bands.of(first) == nil && width >= LeafBands.minSpan }
    }
    var regions = [Int: SampleRegion]()
    for track in tracks {
      let region = SampleRegion(band: band(track, sector, bands), sector: sector)
      if !contains(track.id), let band = region.band { waiting[band] = true }
      regions[track.id] = region
    }
    return regions
  }

  private func band(_ track: LeafTrack, _ sector: Int?, _ bands: LeafBands) -> Int? {
    if sector != nil { return bands.of(track) }
    if !horizontal { return bands.of(track) ?? LeafBands.third(track.box.centerY, 1) }
    if width < LeafBands.minSpan { return LeafBands.third(track.box.centerX, 1) }
    return LeafBands.third(track.box.centerX - left, width)
  }

  func available(_ now: Int, _ sector: Int?) -> Int {
    while let first = times.first, now - first >= LiveTuning.SAMPLE_SPACING_MS {
      times.removeFirst()
    }
    let free =
      sector.map { Self.maxPerAngle - byAngle[$0 % byAngle.count] } ?? Self.pairSize - times.count
    return min(free, LiveTuning.SAMPLE_SIZE - size)
  }

  /// A full band gives way when no uncredited leaf of another band is in view.
  func remaining(_ region: SampleRegion) -> Int {
    guard let band = region.band else { return Self.maxPerBand }
    let free = Self.maxPerBand - byBand[band]
    if free > 0 { return free }
    return waiting.indices.contains(where: { $0 != band && waiting[$0] })
      ? 0 : LiveTuning.SAMPLE_SIZE - size
  }

  func credit(_ id: Int, _ region: SampleRegion, _ now: Int) -> Bool {
    if contains(id) || remaining(region) <= 0 || available(now, region.sector) <= 0 {
      return false
    }
    samples.insert(id)
    if let band = region.band { byBand[band] += 1 }
    if let angle = region.angle { byAngle[angle] += 1 }
    if region.sector == nil { times.append(now) }
    return true
  }

  func hint(_ sector: Int?) -> Hint {
    if size == LiveTuning.SAMPLE_SIZE { return .keepGoing }
    if let sector, byAngle[sector % byAngle.count] >= Self.maxPerAngle { return .moveAround }
    guard let least = byBand.min(), least != byBand.max() else { return .keepGoing }
    switch byBand.firstIndex(of: least) {
    case 0: return horizontal ? .showLeft : .showUpper
    case 1: return .showMiddle
    default: return horizontal ? .showRight : .showLower
    }
  }
}

struct InspectionOption {
  let track: LeafTrack
  let verdict: LeafVerdict
  let region: SampleRegion?
  let quality: Quality?
  let attempted: Int?
  let locked: Bool
  let needsCapture: Bool
  let needsCredit: Bool
  let settled: Bool
  /// The last look gave no vote: too small, blurred, badly lit or refused by Aqua.
  let rejected: Bool
  /// More looks would only help: the leaf has enough of them and waits for time, or it is
  /// settled without a photo from a second view. Only spare places go to it, at the pace of a
  /// retry.
  let optional: Bool

  init(
    _ track: LeafTrack, _ verdict: LeafVerdict, region: SampleRegion? = nil,
    quality: Quality? = nil, attempted: Int? = nil, locked: Bool = false,
    needsCapture: Bool = false, needsCredit: Bool = false, settled: Bool? = nil,
    rejected: Bool? = nil, optional: Bool = false
  ) {
    self.track = track
    self.verdict = verdict
    self.region = region
    self.quality = quality
    self.attempted = attempted
    self.locked = locked
    self.needsCapture = needsCapture
    self.needsCredit = needsCredit
    self.settled = settled ?? verdict.finished
    self.rejected = rejected ?? (quality?.usable == false)
    self.optional = optional
  }

  var flagged: Bool { verdict.flagged && !settled && !optional }

  /// Until the first crop, the short side is the best available proxy for usable pixels.
  var merit: Float { min(track.box.width, track.box.height) * (quality?.weight ?? 0.5) }

  func rested(_ now: Int) -> Bool {
    attempted.map { now - $0 >= LiveTuning.LOOK_RETRY_MS } ?? true
  }
}

/// Choose from current detections only. Reserve places within the group before doing any
/// inference.
enum InspectionSlots {
  static func choose(
    _ options: [InspectionOption], _ now: Int, _ spread: SampleSpread?, _ sector: Int?,
    limit: Int = LiveTuning.INSPECTIONS
  ) -> [InspectionOption] {
    var chosen = [InspectionOption]()
    // A leaf may have settled before sample mode began, or while a spacing limit was full.
    // Recheck it without reopening the verdict.
    var pending = options.filter {
      let sampled = spread?.contains($0.track.id) == true
      return $0.needsCapture || $0.needsCredit
        || (!$0.settled && !$0.optional && ($0.locked || $0.flagged || !sampled))
    }
    let room = spread?.available(now, sector) ?? limit
    while chosen.count < limit {
      let free = room - chosen.filter { reserves($0, spread) }.count
      let open = pending.filter {
        $0.locked || $0.flagged || (free > 0 && eligible($0, chosen, spread))
      }
      guard var next = open.first else { break }
      // The first of equal ones stays.
      for option in open.dropFirst() where after(next, option, now, chosen, spread) {
        next = option
      }
      chosen.append(next)
      pending.removeAll { $0.track.id == next.track.id }
    }
    if chosen.count < limit {
      let taken = Set(chosen.map(\.track.id))
      chosen += options.filter { $0.optional && $0.rested(now) && !taken.contains($0.track.id) }
        .stablySorted { ($0.attempted ?? -1) < ($1.attempted ?? -1) }
        .prefix(limit - chosen.count)
    }
    return chosen
  }

  /// Whether `b` goes before `a`.
  private static func after(
    _ a: InspectionOption, _ b: InspectionOption, _ now: Int, _ chosen: [InspectionOption],
    _ spread: SampleSpread?
  ) -> Bool {
    if a.locked != b.locked { return b.locked }
    // A refused leaf waits, a suspicious one too. Otherwise two that are always refused would
    // hold every place.
    let (readyA, readyB) = (!a.rejected || a.rested(now), !b.rejected || b.rested(now))
    if readyA != readyB { return readyB }
    if a.flagged != b.flagged { return b.flagged }
    if a.rejected != b.rejected { return a.rejected }
    let (placesA, placesB) = (priority(a, chosen, spread), priority(b, chosen, spread))
    if placesA != placesB { return placesB > placesA }
    // Take turns, so all leaves in view settle together. Among equals the larger and sharper one
    // leads.
    let (lastA, lastB) = (a.attempted ?? -1, b.attempted ?? -1)
    if lastA != lastB { return lastB < lastA }
    if a.merit != b.merit { return b.merit > a.merit }
    return b.track.score > a.track.score
  }

  /// An uncredited leaf may earn a place in the sample with this look.
  private static func reserves(_ option: InspectionOption, _ spread: SampleSpread?) -> Bool {
    guard let spread else { return false }
    return !spread.contains(option.track.id) && eligible(option, [], spread)
  }

  private static func reserved(
    _ band: Int?, _ chosen: [InspectionOption], _ spread: SampleSpread?
  ) -> Int {
    guard let band else { return 0 }
    return chosen.filter { $0.region?.band == band && reserves($0, spread) }.count
  }

  private static func eligible(
    _ option: InspectionOption, _ chosen: [InspectionOption], _ spread: SampleSpread?
  ) -> Bool {
    guard let region = option.region, let spread else { return true }
    return spread.remaining(region) > reserved(region.band, chosen, spread)
  }

  private static func priority(
    _ option: InspectionOption, _ chosen: [InspectionOption], _ spread: SampleSpread?
  ) -> Int {
    guard let region = option.region, region.band != nil, let spread else { return 0 }
    return spread.remaining(region) - reserved(region.band, chosen, spread)
  }
}
