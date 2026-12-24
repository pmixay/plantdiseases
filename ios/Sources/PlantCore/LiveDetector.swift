import Foundation

// From a camera image to leaf boxes: the regions the graph sees, its input, its answer and the
// overlap rules (Android's `LeafTiles` and `LeafDetector`). The interpreter itself is the app's.

/// Integer bounds in the same upright frame that Aqua inspects.
struct LeafTile: Equatable {
  private static let left = 1
  private static let top = 2
  private static let right = 4
  private static let bottom = 8

  var x: Int
  var y: Int
  var width: Int
  var height: Int

  func project(_ local: Box, _ frame: LeafTile) -> Box {
    let (w, h) = (Float(width), Float(height))
    return Box(
      left: (Float(x) + local.left * w) / Float(frame.width),
      top: (Float(y) + local.top * h) / Float(frame.height),
      right: (Float(x) + local.right * w) / Float(frame.width),
      bottom: (Float(y) + local.bottom * h) / Float(frame.height))
  }

  /// The sides on which this tile cuts the leaf, as bits. Allow a source pixel of rounding, but
  /// never penalize a real image boundary.
  func cuts(_ local: Box, _ frame: LeafTile) -> Int {
    let (w, h) = (Float(width), Float(height))
    var sides = 0
    if x > 0 && local.left * w <= 1 { sides |= Self.left }
    if y > 0 && local.top * h <= 1 { sides |= Self.top }
    if x + width < frame.width && local.right * w >= w - 1 { sides |= Self.right }
    if y + height < frame.height && local.bottom * h >= h - 1 { sides |= Self.bottom }
    return sides
  }
}

struct LeafTiles {
  /// App budget for matching and drawing. The sidecar still caps each individual inference.
  static let maxMerged = 64
  private static let maxInside: Float = 0.8

  let frame: LeafTile
  let corners: [LeafTile]
  private var cursor = 0

  init(_ width: Int, _ height: Int) {
    frame = LeafTile(x: 0, y: 0, width: width, height: height)
    // Two 5/9 spans overlap by 1/9 of the frame, or 20% of each tile.
    let w = liveRound(Float(width * 5) / 9)
    let h = liveRound(Float(height * 5) / 9)
    corners = (0..<4).map {
      LeafTile(x: ($0 % 2) * (width - w), y: ($0 / 2) * (height - h), width: w, height: h)
    }
  }

  mutating func next(_ accelerated: Bool) -> Range<Int> {
    if accelerated { return corners.indices }
    let index = cursor
    cursor = (cursor + 1) % corners.count
    return index..<(index + 1)
  }

  private struct Projected {
    let detection: LeafDetection
    let tile: Int
    let cuts: Int

    /// Two tiles that end at the same line cut the same slice, so they are one observation.
    func confirms(_ other: Projected, _ iou: Float) -> Bool {
      cuts != 0 && cuts & other.cuts == 0 && tile != other.tile
        && detection.box.iou(other.detection.box) > iou
    }
  }

  /// Calls `detect` once per region. Its results have already passed the per-run NMS and cap.
  mutating func merge(
    _ accelerated: Bool, _ iou: Float, tiled: Bool = true,
    detect: (LeafTile) throws -> [LeafDetection]
  ) rethrows -> [LeafDetection] {
    var accepted = try detect(frame)
    if !tiled { return Array(accepted.prefix(Self.maxMerged)) }
    var projected = [Projected]()
    for index in next(accelerated) {
      let tile = corners[index]
      for leaf in try detect(tile) {
        let mapped = LeafDetection(box: tile.project(leaf.box, frame), score: leaf.score)
        if mapped.box.valid {
          projected.append(
            Projected(detection: mapped, tile: index, cuts: tile.cuts(leaf.box, frame)))
        }
      }
    }
    // A complete observation is already the best confirmation of an edge fragment. Keep its
    // geometry even if the fragment scored higher. Two independent clipped observations can also
    // corroborate each other and compete in the final NMS.
    accepted += projected.filter { $0.cuts == 0 }.map(\.detection)
    let complete = accepted
    for item in projected where item.cuts != 0 {
      let leaf = item.detection
      if complete.contains(where: { Self.sliceOf($0.box, leaf.box, iou) }) { continue }
      if projected.contains(where: { $0.confirms(item, iou) }) { accepted.append(leaf) }
    }
    return DetectorMath.nms(accepted, iou, Self.maxMerged)
  }

  /// A narrow slice of a whole leaf overlaps it too little for the NMS, but lies inside it.
  private static func sliceOf(_ whole: Box, _ fragment: Box, _ iou: Float) -> Bool {
    if whole.iou(fragment) > iou { return true }
    let w = min(whole.right, fragment.right) - max(whole.left, fragment.left)
    let h = min(whole.bottom, fragment.bottom) - max(whole.top, fragment.top)
    return w > 0 && h > 0 && w * h > maxInside * fragment.width * fragment.height
  }
}

/// Where a region lies in the graph's square input.
struct DetectorLetterbox: Equatable {
  let inputSize: Int
  let resizedWidth: Int
  let resizedHeight: Int
  let padLeft: Int
  let padTop: Int

  /// From shares of the square input to shares of the region.
  func restore(_ left: Float, _ top: Float, _ right: Float, _ bottom: Float) -> Box {
    func share(_ value: Float, _ pad: Int, _ size: Int) -> Float {
      min(max((value * Float(inputSize) - Float(pad)) / Float(size), 0), 1)
    }
    let x1 = share(left, padLeft, resizedWidth)
    let y1 = share(top, padTop, resizedHeight)
    let x2 = share(right, padLeft, resizedWidth)
    let y2 = share(bottom, padTop, resizedHeight)
    return Box(left: min(x1, x2), top: min(y1, y2), right: max(x1, x2), bottom: max(y1, y2))
  }
}

enum DetectorMath {
  static func letterbox(_ width: Int, _ height: Int, _ inputSize: Int) -> DetectorLetterbox {
    precondition(width > 0 && height > 0 && inputSize > 0)
    let scale = min(Double(inputSize) / Double(width), Double(inputSize) / Double(height))
    // Python's round on the server: a half goes to the even side.
    func resized(_ side: Int) -> Int {
      max(1, Int((Double(side) * scale).rounded(.toNearestOrEven)))
    }
    let (w, h) = (resized(width), resized(height))
    return DetectorLetterbox(
      inputSize: inputSize, resizedWidth: w, resizedHeight: h, padLeft: (inputSize - w) / 2,
      padTop: (inputSize - h) / 2)
  }

  static func iou(_ a: Box, _ b: Box) -> Float {
    let w = max(0, min(a.right, b.right) - max(a.left, b.left))
    let h = max(0, min(a.bottom, b.bottom) - max(a.top, b.top))
    let intersection = w * h
    let union = a.width * a.height + b.width * b.height - intersection
    return union > 0 ? intersection / union : 0
  }

  static func nms(_ detections: [LeafDetection], _ iouThreshold: Float, _ maxDetections: Int)
    -> [LeafDetection]
  {
    precondition((0...1).contains(iouThreshold) && maxDetections > 0)
    var keep = [LeafDetection]()
    for candidate in detections.stablySorted(by: { $0.score > $1.score }) {
      if keep.contains(where: { iou($0.box, candidate.box) > iouThreshold }) { continue }
      keep.append(candidate)
      if keep.count == maxDetections { break }
    }
    return keep
  }

  /// Decodes the graph's rows of centre x, centre y, width, height and score, in input pixels.
  static func decode(_ values: [Float], _ box: DetectorLetterbox, _ scoreThreshold: Float)
    -> [LeafDetection]
  {
    precondition(values.count % 5 == 0)
    let size = Float(box.inputSize)
    var accepted = [LeafDetection]()
    for row in stride(from: 0, to: values.count, by: 5) {
      let score = values[row + 4]
      if !(score >= scoreThreshold && score <= 1) { continue }
      let (cx, cy, width, height) = (values[row], values[row + 1], values[row + 2], values[row + 3])
      if !cx.isFinite || !cy.isFinite || !width.isFinite || !height.isFinite { continue }
      if width <= 0 || height <= 0 { continue }
      let halfWidth = width / (2 * size)
      let halfHeight = height / (2 * size)
      let restored = box.restore(
        cx / size - halfWidth, cy / size - halfHeight, cx / size + halfWidth,
        cy / size + halfHeight)
      if restored.valid { accepted.append(LeafDetection(box: restored, score: score)) }
    }
    return accepted
  }

  /// The shape both exported graphs declare. Any other one is a model this build cannot read.
  static func outputShapeMatches(_ shape: [Int], _ inputSize: Int) -> Bool {
    rows(inputSize).map { shape == [1, $0, 5] } ?? false
  }

  static func rows(_ inputSize: Int) -> Int? { [320: 2100, 640: 8400][inputSize] }
}

/// The graph's input, NHWC floats. The storage and the normalization tables serve the whole pass.
final class DetectorInput {
  /// PIL letterbox uses grey 114.
  private static let padding: UInt32 = 0x72_7272

  private let size: Int
  private let floats: UnsafeMutableBufferPointer<Float>
  private let normalized: [[Float]]

  init(_ profile: LiveDetectorProfile) {
    size = profile.inputSize
    floats = .allocate(capacity: size * size * 3)
    floats.initialize(repeating: 0)
    normalized = (0..<3).map { channel in
      (0..<256).map { (Float($0) / 255 - profile.mean[channel]) / profile.std[channel] }
    }
  }

  deinit { floats.deallocate() }

  /// The returned bytes are this object's own storage: use them before the next call and do not
  /// keep them.
  func write(_ resized: [UInt32], _ box: DetectorLetterbox) -> Data {
    precondition(box.inputSize == size && resized.count == box.resizedWidth * box.resizedHeight)
    let rows = box.padTop..<(box.padTop + box.resizedHeight)
    let columns = box.padLeft..<(box.padLeft + box.resizedWidth)
    resized.withUnsafeBufferPointer { pixels in
      normalized[0].withUnsafeBufferPointer { red in
        normalized[1].withUnsafeBufferPointer { green in
          normalized[2].withUnsafeBufferPointer { blue in
            var index = 0
            var out = 0
            for row in 0..<size {
              let inside = rows.contains(row)
              for column in 0..<size {
                var pixel = Self.padding
                if inside && columns.contains(column) {
                  pixel = pixels[index]
                  index += 1
                }
                floats[out] = red[Int(pixel >> 16 & 255)]
                floats[out + 1] = green[Int(pixel >> 8 & 255)]
                floats[out + 2] = blue[Int(pixel & 255)]
                out += 3
              }
            }
          }
        }
      }
    }
    return Data(
      bytesNoCopy: UnsafeMutableRawPointer(floats.baseAddress!),
      count: floats.count * MemoryLayout<Float>.size, deallocator: .none)
  }
}

struct DetectorTiming {
  var prepareNs = 0
  var runnerNs = 0
  let inference = TimingSamples()
  let decode = TimingSamples()
  let frame = TimingSamples()
}

/// One installed graph. `run` is the app's interpreter: it takes the input bytes and returns the
/// rows of its output. For one thread.
final class LeafDetector {
  let profile: LiveDetectorProfile
  let modelVersion: String
  /// What runs the graph, as the report names it. The iPhone uses the processor.
  let delegate: String
  private(set) var timing = DetectorTiming()
  private let run: (Data) throws -> [Float]
  private let input: DetectorInput
  private var plans: Plans?

  /// Resize plans depend on frame geometry and the graph, never on a particular leaf.
  private struct Plans {
    struct Region {
      let box: DetectorLetterbox
      let plan: ResizePlan

      init(_ tile: LeafTile, _ inputSize: Int) {
        box = DetectorMath.letterbox(tile.width, tile.height, inputSize)
        plan = ResizePlan(tile.width, tile.height, box.resizedWidth, box.resizedHeight)
      }
    }

    var tiles: LeafTiles
    let whole: Region
    let corner: Region

    init(_ width: Int, _ height: Int, _ inputSize: Int) {
      tiles = LeafTiles(width, height)
      whole = Region(tiles.frame, inputSize)
      corner = Region(tiles.corners[0], inputSize)
    }
  }

  init(
    _ profile: LiveDetectorProfile, modelVersion: String, delegate: String = "cpu",
    run: @escaping (Data) throws -> [Float]
  ) {
    self.profile = profile
    self.modelVersion = modelVersion
    self.delegate = delegate
    self.run = run
    input = DetectorInput(profile)
  }

  var accelerated: Bool { delegate != "cpu" }

  /// `tiled` also looks at a corner of the frame for small leaves, at all four when accelerated.
  func detect(_ image: UprightImage, tiled: Bool = false) throws -> [LeafDetection] {
    let start = liveClockNanos()
    defer { timing.frame.add(nanos: liveClockNanos() - start) }
    if plans?.tiles.frame.width != image.width || plans?.tiles.frame.height != image.height {
      plans = Plans(image.width, image.height, profile.inputSize)
    }
    guard let plans else { return [] }
    return try self.plans?.tiles.merge(accelerated, profile.nmsThreshold, tiled: tiled) { tile in
      try look(image, tile, tile == plans.tiles.frame ? plans.whole : plans.corner)
    } ?? []
  }

  private func look(_ image: UprightImage, _ tile: LeafTile, _ region: Plans.Region) throws
    -> [LeafDetection]
  {
    let start = liveClockNanos()
    let resized = region.plan.resize(image, x: tile.x, y: tile.y)
    let tensor = input.write(resized, region.box)
    let prepared = liveClockNanos()
    let values = try run(tensor)
    let inference = liveClockNanos() - prepared
    timing.runnerNs += inference
    timing.inference.add(nanos: inference)
    timing.prepareNs += prepared - start
    guard values.count == DetectorMath.rows(profile.inputSize).map({ $0 * 5 }),
      values.allSatisfy(\.isFinite)
    else { throw APIError.invalid }
    let decoding = liveClockNanos()
    defer { timing.decode.add(nanos: liveClockNanos() - decoding) }
    return DetectorMath.nms(
      DetectorMath.decode(values, region.box, profile.scoreThreshold), profile.nmsThreshold,
      profile.maxDetections)
  }
}

/// Which graph a 2D pass runs. Both are installed, and the larger one sees smaller leaves.
enum DetectorChoice {
  /// The larger graph must answer within this time.
  static let maxMs = 120.0

  /// `probesMs` are a few runs of the 640 px graph on this phone. The first one also warms the
  /// interpreter up, so it does not count.
  static func large(_ probesMs: [Double]) -> Bool {
    let runs = probesMs.dropFirst().sorted()
    return !runs.isEmpty && runs[runs.count / 2] < maxMs
  }
}

/// Keep tile-only leaves inside the association window, with at least two quick updates per sweep
/// on an accelerated detector.
struct TileCadence {
  private var lastSweep: Int?
  private var quickFrames = 0

  mutating func next(_ now: Int, cpu: Bool, headroom: Float? = nil) -> Bool {
    var interval = 4
    if cpu {
      interval = 1
    } else if let lastSweep, now - lastSweep >= 700 {
      interval = 2
    }
    if let headroom, headroom >= FramePace.hot { interval *= 2 }
    if lastSweep == nil || quickFrames >= interval {
      lastSweep = now
      quickFrames = 0
      return true
    }
    quickFrames += 1
    return false
  }
}
