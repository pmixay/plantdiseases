import Foundation

// One pass over a plant: which boxes are which leaves, what each has shown, which photos to
// keep and when it is enough (Android's `LivePass`).

/// A crop from one observed leaf. Missing classifier and rejected votes are distinct from
/// healthy.
struct LeafObservation {
  var quality: Quality
  var probabilities = [String: Float]()
  var abstained = true
  var appearance: Int64?
  var pose: LeafPose?
}

struct VisibleLeaf: Equatable, Identifiable {
  let id: Int
  let box: Box
  let state: LeafState
  let checking: Bool
  let sampled: Bool
  /// Checked well enough for this pass. It says nothing about health: only `state` does.
  let settled: Bool
  let hint: Hint?
  let primary: Bool
  let locked: Bool
  let captured: Bool
  /// Every look failed for a while: too small, blurred or no leaf at all. The pass does not wait
  /// for it.
  let skipped: Bool

  init(
    id: Int, box: Box, state: LeafState, checking: Bool = false, sampled: Bool = false,
    settled: Bool? = nil, hint: Hint? = nil, primary: Bool = false, locked: Bool = false,
    captured: Bool = false, skipped: Bool = false
  ) {
    self.id = id
    self.box = box
    self.state = state
    self.checking = checking
    self.sampled = sampled
    self.settled = settled ?? (sampled || state == .healthy)
    self.hint = hint
    self.primary = primary
    self.locked = locked
    self.captured = captured
    self.skipped = skipped
  }

  var flagged: Bool { !settled && (state == .unsure || state == .diseased) }
}

/// Where a settled leaf with a known place in space lies in this frame, also when no box was
/// found for it.
struct LeafMark: Equatable, Identifiable {
  var x: Float
  var y: Float
  var id = 0
}

/// What one update gives the screen (Android's `LiveFrame`).
struct LivePassFrame: Equatable {
  var leaves: [VisibleLeaf]
  var hint: Hint
  var target: Int
  var finishedLeaves: Int
  var flagged = 0
  var scanType = ScanType.leafByLeaf
  var lockedId: Int?
  var justCaptured = false
  /// Leaves with a photo to send.
  var photos = 0
  /// Distinct camera directions around the plant. Nil without AR.
  var angles: Int?
  var marks = [LeafMark]()
  /// Set on the frame that ends the pass.
  var endReason: EndReason?

  /// Every wanted leaf is settled, no suspicion is open and an AR walk saw enough directions.
  var covered: Bool {
    !leaves.isEmpty && target > 0 && finishedLeaves >= target && flagged == 0
      && (angles.map { $0 >= LiveTuning.AR_MIN_ANGLES } ?? true)
      && (scanType == .sample || leaves.allSatisfy { $0.settled || $0.skipped })
  }

  var progress: Float {
    Guidance.progress(
      finishedLeaves: finishedLeaves, target: target, angles: angles, covered: covered)
  }
}

/// What a finished pass leaves behind. The phone's decisions are frozen in it before any answer
/// of the server can arrive.
struct LivePassEnd {
  let report: LiveSessionReport
  /// The photos for the server, at most eight. `LiveReview` takes them.
  let frames: [LiveFrame]
  /// The wide photo for the identification.
  let overview: Data?
}

/// Makes a value on the first call and keeps it, also when it is nil.
private final class Lazily<Value> {
  private let make: () -> Value
  private(set) lazy var value = make()

  init(_ make: @escaping () -> Value) {
    self.make = make
  }
}

/// One instance per pass, for one thread until `finish`. `crop` photographs one leaf from the
/// frame being observed. Without it, a leaf's photo is the whole encoded frame.
final class LivePass {
  /// Two centres closer than this are one leaf.
  private static let markSpacingMeters: Float = 0.025

  private final class ActiveLeaf {
    let ledger: EvidenceLedger
    var lastSeen = 0
    var attempted: Int?
    var quality: Quality?
    var hint = Hint.keepGoing
    var captured = false
    var photographed = false
    private(set) var rejected = false
    private(set) var skipped = false
    private var failures = 0
    private var firstFailure = 0
    private var bandLeaves = 0

    init(temperature: Float) {
      ledger = EvidenceLedger(temperature: temperature)
    }

    /// Accepted looks a leaf needs, and the time they have to span. A suspicion needs more of
    /// both.
    private var enoughLooks: Bool {
      ledger.looks
        >= (ledger.verdict.flagged ? LiveTuning.FLAG_LOOKS : LiveTuning.SETTLE_LOOKS)
    }
    private var enoughMs: Int {
      ledger.verdict.flagged ? LiveTuning.FLAG_MS : LiveTuning.SETTLE_MS
    }

    func settled(_ now: Int) -> Bool {
      ledger.verdict.finished
        || (photographed && enoughLooks && now - ledger.firstAcceptedMs >= enoughMs)
    }

    /// Time alone will settle it, or a second view would only add to it. Another photo then fits
    /// a spare place.
    func optional(_ now: Int) -> Bool {
      if skipped { return true }
      if settled(now) {
        return ledger.verdict.bestTimestampMs != nil && ledger.alternateMs == nil
      }
      return photographed && enoughLooks
    }

    /// Bad light is no reason to give up on a leaf. The hint asks for a lamp instead.
    func looked(_ now: Int, accepted: Bool, _ seen: Quality) {
      rejected = !accepted
      if accepted {
        skipped = false
      } else if ledger.looks == 0 && Guidance.lightingHint(seen.exposure) == nil {
        if failures == 0 { firstFailure = now }
        failures += 1
        skipped =
          failures >= LiveTuning.SKIP_ATTEMPTS && now - firstFailure >= LiveTuning.SKIP_MS
      }
    }

    /// The place in the plant is best known from the update that showed the most leaves
    /// together.
    func placed(_ together: Int) -> Bool {
      if together < bandLeaves { return false }
      bandLeaves = together
      return true
    }
  }

  private let temperature: Float
  private let crop: ((Box) -> LeafPhoto?)?
  private let tracker = LeafTracker()
  private let candidates = LiveCandidates()
  private var active = [Int: ActiveLeaf]()
  private var reports = [Int: LiveTrackReport]()
  private var plan = ScanPlan()
  private let spread = SampleSpread()
  private var bands = LeafBands()
  private var coverage = LiveCoverage()
  private var settledIds = Set<Int>()
  private var skippedIds = Set<Int>()
  private var angles = Set<Int>()
  /// In the order the leaves settled.
  private var marks = [(id: Int, point: ArWorldPoint)]()
  private var photographed = 0
  private var zoom: Float = 1
  private var overview: Data?
  private var overviewRank: Float = 0
  private var finished = false
  private var lockedId: Int?
  private var histogram = [Int](repeating: 0, count: EvidenceLedger.maxViews + 1)
  let trackerTiming = TimingSamples()

  /// Looks per update. An accelerated detector leaves time for one more.
  var inspections = LiveTuning.INSPECTIONS

  init(temperature: Float = 1, crop: ((Box) -> LeafPhoto?)? = nil) {
    self.temperature = temperature
    self.crop = crop
  }

  /// A photo from before the tap already serves the tapped leaf.
  func lock(_ id: Int?) {
    lockedId = id.flatMap { active[$0] == nil ? nil : $0 }
    if let lockedId { candidates.markChosen(lockedId) }
  }

  /// The camera zoomed by `ratio`, so every leaf grew or shrank without being another one.
  func rescale(_ ratio: Float) {
    if !ratio.isFinite || ratio <= 0 { return }
    tracker.rescale(ratio)
    zoom *= ratio
  }

  func snapshot(_ metrics: LiveSessionReport) -> LiveSessionReport {
    var report = metrics
    report.total_tracks = reports.count
    report.skipped = skippedIds.count
    report.views_per_track = histogram
    report.track_temperature = temperature
    return report
  }

  /// Look at a few leaves per frame. Lazily encode the whole frame at most once, for the wide
  /// photo. `sector` is the camera's place around the plant in AR.
  func observe(
    _ detections: [LeafDetection], _ timestampMs: Int, depth: ArDepthSnapshot? = nil,
    sector: Int? = nil, inspect: (LeafTrack) -> LeafObservation,
    encode: @escaping () -> Data?
  ) -> LivePassFrame {
    precondition(!finished, "a pass ends once")
    let trackerStart = liveClockNanos()
    let tracks = tracker.update(detections, timestampMs, depth: depth, locked: lockedId)
    trackerTiming.add(nanos: liveClockNanos() - trackerStart)
    let alive = tracker.activeIds
    active = active.filter { alive.contains($0.key) }
    if let id = lockedId, active[id] == nil { lockedId = nil }
    for track in tracks {
      if active[track.id] == nil {
        active[track.id] = ActiveLeaf(temperature: temperature)
        reports[track.id] = LiveTrackReport(
          id: track.id, views: 0, probabilities: [:], state: .scanning)
        histogram[0] += 1
      }
      leaf(track).lastSeen = timestampMs
    }
    let judged = tracks.filter { !leaf($0).skipped }
    place(tracks, judged, timestampMs, ar: sector != nil)
    plan.update(timestampMs, visible: judged.count, sampled: spread.size)
    let sampling = plan.type == .sample ? spread : nil
    let regions = sampling?.regions(judged, sector, bands) ?? [:]
    let options = tracks.map { option($0, regions[$0.id], timestampMs, sector) }
    let slots = InspectionSlots.choose(options, timestampMs, sampling, sector, limit: inspections)
    let frame = Lazily {
      encode().flatMap { (1...UploadGuard.maxBytes).contains($0.count) ? $0 : nil }
    }
    var hint = Guidance.hint(tracks.count)
    var justCaptured = false
    for slot in slots {
      let captured = record(
        slot, inspect(slot.track), timestampMs, tracks, isolated: detections.count == 1, frame)
      if captured { justCaptured = true }
      let leaf = leaf(slot.track)
      // The pass does not wait for a skipped leaf, so its trouble is no advice for the others.
      if slot.locked || (hint == .keepGoing && !leaf.skipped && !slots[0].locked) {
        hint = leaf.hint
      }
    }
    if !tracks.isEmpty && tracks.allSatisfy({ leaf($0).skipped }) { hint = trouble(tracks) }
    if let sector, !tracks.isEmpty { angles.insert(sector % ArCoverageGrid.defaultAzimuthSectors) }
    for track in tracks { note(track, timestampMs) }
    let visible = tracks.map { visible($0, slots, sampling, timestampMs) }

    // A single missed tile must not end the pass or hold it back. Depth can keep an ID alive for
    // longer, but only the first second of absence counts.
    let recent = active.values.filter { timestampMs - $0.lastSeen < LeafTracker.imageTtlMs }
    let flagged = recent.filter { $0.ledger.verdict.flagged && !$0.settled(timestampMs) }.count
    let settled = recent.filter { $0.settled(timestampMs) }.count
    let checked = sampling?.size ?? min(settled, plan.target)
    if hint == .keepGoing && flagged == 0 {
      if let sampling {
        hint = sampling.hint(sector)
      } else if visible.allSatisfy({ $0.settled || $0.skipped }) && checked < plan.target {
        hint = .showMore
      }
    }
    var result = LivePassFrame(
      leaves: visible, hint: hint, target: plan.target, finishedLeaves: checked, flagged: flagged,
      scanType: plan.type, lockedId: lockedId, justCaptured: justCaptured, photos: candidates.size,
      angles: sector == nil ? nil : angles.count, marks: depth.map(project) ?? [])
    let progress = photographed + settledIds.count + spread.size + angles.count
    let blocked = zip(tracks, visible).contains { track, shown in
      shown.locked && !shown.captured && !leaf(track).ledger.hasCompletePhoto
    }
    result.endReason = coverage.update(timestampMs, result, progress: progress, blocked: blocked)
    return result
  }

  /// Every track in view has an entry.
  private func leaf(_ track: LeafTrack) -> ActiveLeaf { active[track.id]! }

  /// Nothing in view can be judged. Keep saying why, also between two looks.
  private func trouble(_ tracks: [LeafTrack]) -> Hint {
    let largest = tracks.max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    guard let track = tracks.first(where: { $0.id == lockedId }) ?? largest else {
      return .findLeaves
    }
    // Aqua refused a good crop, so this is no leaf.
    let hint = leaf(track).hint
    return hint == .keepGoing ? .findLeaves : hint
  }

  private func option(_ track: LeafTrack, _ region: SampleRegion?, _ now: Int, _ sector: Int?)
    -> InspectionOption
  {
    let leaf = leaf(track)
    let locked = lockedId == track.id
    let awaitingCredit =
      region.map {
        !spread.contains(track.id) && spread.remaining($0) > 0 && spread.available(now, sector) > 0
      } ?? false
    return InspectionOption(
      track, leaf.ledger.verdict, region: region, quality: leaf.quality, attempted: leaf.attempted,
      locked: locked, needsCapture: locked && (!leaf.captured || awaitingCredit),
      needsCredit: awaitingCredit && leaf.settled(now), settled: leaf.settled(now),
      rejected: leaf.rejected, optional: leaf.optional(now))
  }

  private func visible(
    _ track: LeafTrack, _ slots: [InspectionOption], _ sampling: SampleSpread?, _ now: Int
  ) -> VisibleLeaf {
    let leaf = leaf(track)
    let checking = slots.contains { $0.track.id == track.id }
    return VisibleLeaf(
      id: track.id, box: track.box, state: leaf.ledger.verdict.state, checking: checking,
      sampled: sampling?.contains(track.id) == true, settled: leaf.settled(now),
      hint: checking ? leaf.hint : nil, primary: slots.first?.track.id == track.id,
      locked: track.id == lockedId, captured: leaf.captured, skipped: leaf.skipped)
  }

  /// Remember where in the plant each leaf sits, for the result page.
  private func place(_ tracks: [LeafTrack], _ judged: [LeafTrack], _ now: Int, ar: Bool) {
    bands.update(judged, now, ar: ar)
    for track in tracks {
      guard let band = bands.of(track) else { continue }
      if leaf(track).placed(judged.count) { candidates.markBand(track.id, band) }
    }
  }

  /// Pass-wide memory of a leaf. It outlives the track.
  private func note(_ track: LeafTrack, _ now: Int) {
    let leaf = leaf(track)
    if leaf.skipped { skippedIds.insert(track.id) } else { skippedIds.remove(track.id) }
    if !leaf.settled(now) { return }
    settledIds.insert(track.id)
    guard track.stableDepth, let point = track.world else { return }
    // The same leaf can come back under a new ID. One place in space keeps one mark.
    marks.removeAll {
      $0.id != track.id && $0.point.distance(to: point) < Self.markSpacingMeters
    }
    if let known = marks.firstIndex(where: { $0.id == track.id }) {
      marks[known].point = point
    } else {
      marks.append((track.id, point))
    }
  }

  private func project(_ depth: ArDepthSnapshot) -> [LeafMark] {
    let inside: ClosedRange<Float> = 0...1
    return marks.compactMap { id, point in
      guard let (x, y) = depth.project(point), inside.contains(x), inside.contains(y) else {
        return nil
      }
      return LeafMark(x: x, y: y, id: id)
    }
  }

  /// A capture can earn sample credit before the independent views settle the verdict.
  private func record(
    _ slot: InspectionOption, _ observation: LeafObservation, _ timestampMs: Int,
    _ tracks: [LeafTrack], isolated: Bool, _ frame: Lazily<Data?>
  ) -> Bool {
    let track = slot.track
    let box = track.box
    let photo = Lazily { [crop] () -> LeafPhoto? in
      let taken: LeafPhoto?
      if let crop {
        taken = crop(box)
      } else {
        taken = frame.value.map { LeafPhoto(jpeg: $0, box: box) }
      }
      return taken.flatMap { UploadGuard.accepts($0, observation.quality) ? $0 : nil }
    }
    let region = slot.region
    let leaf = leaf(track)
    leaf.attempted = timestampMs
    leaf.quality = observation.quality
    let ledger = leaf.ledger
    let complete = box.left > 0 && box.right < 1 && box.top > 0 && box.bottom < 1
    let capture = slot.needsCapture && complete
    let previousViews = ledger.verdict.independentViews
    ledger.zoom = zoom
    let vote = ledger.observe(
      timestampMs, observation.probabilities, observation.quality,
      abstained: observation.abstained, embeddingHash: observation.appearance,
      pose: observation.pose, isolated: isolated, capture: capture && !leaf.captured,
      photoOnly: slot.verdict.finished, complete: complete,
      canStorePhoto: { (complete || (!slot.locked && !leaf.captured)) && photo.value != nil })
    histogram[previousViews] -= 1
    histogram[vote.independentViews] += 1
    // A fresh usable view can earn credit without replacing a better JPEG.
    let accepted = ledger.lastAcceptedMs == timestampMs
    let skipped = leaf.skipped
    leaf.looked(timestampMs, accepted: accepted, observation.quality)
    if leaf.skipped && !skipped { plan.skipped() }
    let stored = vote.bestTimestampMs == timestampMs || ledger.alternateMs == timestampMs
    let capturedView = capture && accepted && photo.value != nil
    let justCaptured = capturedView && !leaf.captured
    if capturedView {
      leaf.captured = true
      if !stored { candidates.markChosen(track.id) }
    }
    if stored && !leaf.photographed {
      leaf.photographed = true
      photographed += 1
    }
    // Credit before the photo is ranked: a leaf of the sample must not lose its photo to the
    // others.
    let settled = leaf.settled(timestampMs)
    let credit =
      vote.bestTimestampMs != nil && (slot.locked ? capturedView : settled && accepted)
    if credit, let region, spread.credit(track.id, region, timestampMs) {
      candidates.markSample(track.id, region)
    }
    if stored, let taken = photo.value {
      candidates.offer(
        track.id, ledger, timestampMs, taken.box, taken.jpeg,
        selected: leaf.captured || slot.locked)
      considerOverview(tracks, observation.quality, frame)
    }
    reports[track.id] = LiveTrackReport(
      id: track.id, views: vote.independentViews, probabilities: vote.probabilities,
      state: vote.state)
    if slot.needsCapture && !complete {
      leaf.hint = .fitLeaf
    } else if slot.locked && leaf.captured, let region, !spread.contains(track.id) {
      leaf.hint = spread.hint(region.sector)
    } else {
      leaf.hint = Guidance.hint(
        tracks.count, observation.quality, settled ? nil : vote,
        sinceFirstViewMs: timestampMs - ledger.firstAcceptedMs)
    }
    return justCaptured
  }

  private func considerOverview(
    _ tracks: [LeafTrack], _ quality: Quality, _ frame: Lazily<Data?>
  ) {
    let whole = tracks.filter {
      $0.box.left > 0.02 && $0.box.right < 0.98 && $0.box.top > 0.02 && $0.box.bottom < 0.98
    }.count
    let rank = Float(whole) + quality.weight * 0.5
    if rank > overviewRank, let bytes = frame.value {
      overviewRank = rank
      overview = bytes
    }
  }

  /// Freeze the phone decisions before any asynchronous server result can arrive.
  func finish(_ metrics: LiveSessionReport, _ reason: EndReason) -> LivePassEnd {
    precondition(!finished, "a pass ends once")
    finished = true
    var report = snapshot(metrics)
    report.tracks = reports.values.sorted { $0.id < $1.id }
    report.completed = true
    report.covered = reason == .covered
    report.scan_type = plan.type
    report.sample_target = plan.type == .sample ? plan.target : nil
    report.end_reason = reason.rawValue
    return LivePassEnd(report: report, frames: candidates.select(), overview: overview)
  }
}
