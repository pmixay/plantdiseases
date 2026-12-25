import ARKit
import CoreVideo
import Darwin
import Foundation

/// One additional Metal destination can be filled during inference. A dropped
/// packet releases its lease when Metal finishes, never while the GPU is writing.
final class LeafPreparer: @unchecked Sendable {
  final class Lease {
    let owner: LeafPreparer
    let ms: Double
    init(_ owner: LeafPreparer, ms: Double) { self.owner = owner; self.ms = ms }
    var image: CVPixelBuffer { owner.pixels.image }
    deinit { owner.release() }
  }
  private let pixels: LivePixels
  private let lock = NSLock()
  private var busy = false
  init() throws { pixels = try LivePixels(side: 640) }
  private func release() { lock.withLock { busy = false } }

  func prepare(_ frame: LiveFrame) -> Task<Lease, Error>? {
    let free = lock.withLock {
      if busy { return false }
      busy = true
      return true
    }
    guard free else { return nil }
    return Task.detached(priority: .userInitiated) {
      do {
        let start = LiveTiming.now
        try await self.pixels.render(frame, frame.geometry(region: nil))
        return Lease(self, ms: LiveTiming.now - start)
      } catch {
        self.release()
        throw error
      }
    }
  }
}

struct LeafPacket {
  let frame: LiveFrame
  let time: Int
  let scene: LeafScene
  let depth: CVPixelBuffer?
  let still, canTakeStill: Bool
  let prepared: Task<LeafPreparer.Lease, Error>?
}

struct LeafDisplay {
  let snapshot: LeafSnapshot
  let time: Int
  let scene: LeafScene
  let marks: [LeafPoint]
  let submission: LeafSubmission
}

/// Owned by one detached task. Neither the display link nor the session delegate
/// waits for it. Only the newest packet waits during a slow prediction.
final class LeafWorker {
  private let camera: LeafCamera
  private let models: LiveModels
  private let pass: LeafPass
  private let luma = LeafLuma()
  private let encoder = LeafEncoder()
  private var previous: LeafScene?
  private var tiles = LeafTileRule()
  private var metrics = LeafMetrics()
  private var start: Int?
  private var centre: LeafPoint?
  private var centring = LeafCentring()
  private var lastBoxes = [LiveBox]()

  init(camera: LeafCamera, models: LiveModels) {
    self.camera = camera
    self.models = models
    pass = LeafPass(ar: camera.ar != nil, temperature: models.trackTemperature, sides: models.views)
    var info = utsname()
    if uname(&info) == 0 {
      metrics.device_model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    metrics.version = models.version
    metrics.track_temperature = models.trackTemperature
    metrics.thermalStart = ProcessInfo.processInfo.thermalState.rawValue
  }

  func run(_ show: @escaping @MainActor (LeafDisplay) -> Void) async throws {
    let backend = await models.detector.backend
    metrics.detectorPlan = backend
    metrics.aquaPlan = await models.aqua.backend
    metrics.warmMS = backend.warmMS
    camera.pace(backend)
    let preparer = try LeafPreparer()
    try Task.checkCancellation()
    camera.enableDetection(preparer)
    var lastUI = -1000
    var count = 0
    for await _ in camera.stream {
      try Task.checkCancellation()
      guard let display = try await processNext() else { continue }
      try Task.checkCancellation()
      camera.publish(display)
      let next = display.snapshot.steps
      if display.snapshot.complete || next != count || display.time - lastUI >= 150 {
        lastUI = display.time
        count = next
        camera.follow(display.snapshot)
        await show(display)
      }
      if display.snapshot.complete { return }
      if display.snapshot.wantsStill { camera.requestStill() }
    }
  }

  /// End the packet lifetime before waiting for SwiftUI on the main actor.
  private func processNext() async throws -> LeafDisplay? {
    guard let packet = camera.nextPacket() else { return nil }
    var failed = false
    defer { if packet.still { camera.consumedStill(failed: failed) } }
    do {
      return try await update(packet)
    } catch is LiveSkip {
      return nil
    } catch {
      if packet.still { failed = true; return nil }
      throw error
    }
  }

  private func detect(_ packet: LeafPacket, _ grid: LeafTiles) async throws -> [LiveBox] {
    var frame = packet.frame
    let lease = try await packet.prepared?.value
    frame.prepared = lease?.image
    defer { withExtendedLifetime(lease) {} }
    let whole = try await models.detector.detect(frame, region: nil)
    record(whole.timing)
    metrics.prepareMS += lease?.ms ?? 0
    let heat = whole.timing.thermal.rawValue
    let regions = packet.still ? grid.parts :
      tiles.next(grid, last: lastBoxes, heat: heat, slow: whole.timing.predictionMS > 75)
    var extra = [(LiveRegion, [LiveBox])]()
    for region in regions {
      try Task.checkCancellation()
      let tile = try await models.detector.detect(packet.frame, region: region)
      record(tile.timing)
      metrics.tiles += 1
      extra.append((region, tile.value))
    }
    let boxes = grid.merge(whole.value, extra, iou: models.iou)
    lastBoxes = boxes
    return boxes
  }

  private func record(_ timing: LiveTiming) {
    metrics.prepareMS += timing.prepareMS
    metrics.detectorMS += timing.predictionMS
    metrics.decodeMS += timing.decodeMS
    metrics.backend = timing.backend
    metrics.thermalEnd = timing.thermal.rawValue
  }

  private func update(_ packet: LeafPacket) async throws -> LeafDisplay {
    let frame = packet.frame, now = packet.time, view = packet.scene
    let full = try frame.geometry(region: nil).region
    if start == nil { start = now }
    let grid = LeafTiles(width: full.width, height: full.height)
    let boxes = try await detect(packet, grid)
    let backend = await models.detector.backend
    camera.pace(backend)
    let shift = previous.flatMap { old in
      old.generation == view.generation ? view.transform.since(old.transform) : nil
    }
    previous = view
    let asked = camera.takeReset()
    if let id = camera.takeTap() { pass.tap(id) }
    var spots = [LeafSpot]()
    var rays = 0
    func sight(_ track: LeafTrack) -> LeafPose? {
      if let phone = view.phone { return phone.sight(track.box, aspect: Float(view.aspect)) }
      guard let cameraPose = view.pose else { return nil }
      if let point = track.world,
        let relative = LeafPose.from(point, camera: cameraPose.origin, relativeToLeaf: true) { return relative }
      return centre.flatMap { LeafPose.from($0, camera: cameraPose.origin) }
    }
    let slots = pass.begin(boxes, at: now, shift: shift, still: packet.still, upright: view.upright,
                           aspect: Float(view.aspect), poseOf: sight, locate: { box in
      guard let session = self.camera.ar, let pose = view.pose else { return nil }
      rays += 1
      let point = pose.locate(box, depth: packet.depth, session: session, raycast: rays <= 8)
      spots.append(pose.spot(box, at: point))
      return point
    }, projects: { point, box in
      guard let p = view.pose?.project(point) else { return false }
      return box.contains(p.x, p.y, inset: 0.25)
    })
    let due = centring.due(now, ready: !spots.isEmpty, centred: centre != nil)
    if let cameraPose = view.pose, asked || due {
      if spots.isEmpty { spots = [LeafSpot(x: 0.5, y: 0.5, measured: nil, guess: 0.5)] }
      if let middle = centring.choose(spots, at: now, asked: asked) {
        let next = cameraPose.point(middle)
        if asked || centre.map({ leafDistance($0, next) >= 0.15 }) != false {
          centre = next
          pass.centreAgain()
        }
      }
    }
    let pose = view.pose.flatMap { p in centre.flatMap { LeafPose.from($0, camera: p.origin) } }
    var looks = [Int: LeafLook]()
    for t in slots {
      try Task.checkCancellation()
      let crop = t.box.crop(full.width, full.height)
      var look = try luma.measure(frame.buffer, crop: crop)
      metrics.crops += 1
      if look.quality.side < 160 { metrics.small += 1 }
      if look.quality.problem == nil {
        if pass.recognize(t, appearance: look.hash) { continue }
        let sample = try await models.aqua.classify(frame, region: crop)
        metrics.classified += 1
        metrics.classifier = sample.timing.backend
        metrics.aquaMS += sample.timing.predictionMS
        look.probabilities = sample.value.all_probs ?? [:]
        look.abstained = sample.value.reason != nil
        look.pose = sight(t)
      }
      looks[t.id] = look
    }
    try Task.checkCancellation()
    let snapshot = pass.finish(looks, pose: pose, tracking: camera.ar == nil || view.pose != nil,
                               centred: centre != nil, canTakeStill: packet.canTakeStill, exposure: view.exposure, photo: { id, box in
      let crop = box.crop(full.width, full.height, margin: 0.1)
      guard let data = self.encoder.jpeg(frame, region: crop) else { return nil }
      let target = box.relative(to: crop, width: full.width, height: full.height)
      return LeafPhoto(id: id, time: now, target: target, jpeg: data)
    }, wide: { self.encoder.jpeg(frame, region: full) })
    metrics.detectorPlan = backend
    metrics.aquaPlan = await models.aqua.backend
    metrics.frames += 1
    if packet.still { metrics.stills += 1 }
    metrics.elapsedMS = LiveTiming.now - Double(start ?? now)
    metrics.directions = snapshot.directions.covered.count
    metrics.goal = snapshot.goal
    let submission = LeafSubmission(photos: pass.selected, overview: pass.overview,
                                    outlines: pass.outlines, metrics: pass.report(metrics))
    return LeafDisplay(snapshot: snapshot, time: now, scene: view,
                       marks: pass.collected.filter { !$0.partial }.compactMap(\.world), submission: submission)
  }
}
