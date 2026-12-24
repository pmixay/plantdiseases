import Foundation

// The walk around a plant in AR: directions, height bands and the place of a leaf in space
// (Android's `ArCoverage`, `ArScanGuide`, `ArAutoAnchor` and `ArDepthSnapshot`). ARKit and
// ARCore share the conventions used here: metres, y up, a camera that looks along its own -z.
// World coordinates never go into the report or the confirmation request.

/// A point in world space, in metres.
struct ArWorldPoint: Equatable {
  var x: Float
  var y: Float
  var z: Float

  var finite: Bool { x.isFinite && y.isFinite && z.isFinite }

  func distance(to other: ArWorldPoint) -> Float {
    let dx = x - other.x
    let dy = y - other.y
    let dz = z - other.z
    return (dx * dx + dy * dy + dz * dz).squareRoot()
  }
}

/// The plant's anchor, in the same world coordinates as the camera.
struct ArPlantAnchor: Equatable {
  var point: ArWorldPoint
}

/// Where a camera is, seen from a point.
struct ArRelativePose: Equatable {
  var azimuthDegrees: Float
  var elevationDegrees: Float
  var distanceMeters: Float

  var finite: Bool {
    azimuthDegrees.isFinite && elevationDegrees.isFinite && distanceMeters.isFinite
      && distanceMeters > 0
  }
}

/// A sector around the plant.
struct ArCoverageSector: Equatable {
  var azimuthIndex: Int
  var heightBand: Int
  var azimuthCenterDegrees: Float
  var azimuthSectorCount = ArCoverageGrid.defaultAzimuthSectors

  var index: Int { heightBand * azimuthSectorCount + azimuthIndex }
}

/// Splits a plant's local space into horizontal sectors and height bands.
struct ArCoverageGrid {
  static let defaultAzimuthSectors = 12
  static let defaultHeightBands = 2
  private static let turn: Float = 360

  let azimuthSectors: Int
  let heightBands: Int
  let minRadiusMeters: Float
  let maxRadiusMeters: Float
  let verticalRangeMeters: Float
  private(set) var coveredSectors = Set<Int>()

  init(
    azimuthSectors: Int = defaultAzimuthSectors, heightBands: Int = defaultHeightBands,
    minRadiusMeters: Float = 0.15, maxRadiusMeters: Float = 4, verticalRangeMeters: Float = 1.5
  ) {
    precondition((4...72).contains(azimuthSectors) && (1...8).contains(heightBands))
    precondition(minRadiusMeters.isFinite && minRadiusMeters > 0)
    precondition(maxRadiusMeters.isFinite && maxRadiusMeters > minRadiusMeters)
    precondition(verticalRangeMeters.isFinite && verticalRangeMeters > 0)
    self.azimuthSectors = azimuthSectors
    self.heightBands = heightBands
    self.minRadiusMeters = minRadiusMeters
    self.maxRadiusMeters = maxRadiusMeters
    self.verticalRangeMeters = verticalRangeMeters
  }

  var totalSectors: Int { azimuthSectors * heightBands }
  var coverageFraction: Float { Float(coveredSectors.count) / Float(totalSectors) }

  /// Marks a valid observation and returns its sector.
  @discardableResult
  mutating func observe(_ anchor: ArPlantAnchor, _ point: ArWorldPoint) -> ArCoverageSector? {
    guard let sector = sector(anchor, point) else { return nil }
    coveredSectors.insert(sector.index)
    return sector
  }

  func sector(_ anchor: ArPlantAnchor, _ point: ArWorldPoint) -> ArCoverageSector? {
    if !anchor.point.finite || !point.finite { return nil }
    let dx = point.x - anchor.point.x
    let dz = point.z - anchor.point.z
    let radius = Float(hypot(Double(dx), Double(dz)))
    if !radius.isFinite || !(minRadiusMeters...maxRadiusMeters).contains(radius) { return nil }
    // The height bands describe the plant's local vertical span. Do not clamp a camera far above
    // or below that span into an edge band, because that would count coverage from an invalid
    // pose.
    let relativeHeight = point.y - anchor.point.y
    if !relativeHeight.isFinite || abs(relativeHeight) > verticalRangeMeters { return nil }
    let azimuth = Self.azimuth(dx, dz)
    let azimuthIndex = min(
      max(Int((azimuth / Self.turn * Float(azimuthSectors)).rounded(.down)), 0), azimuthSectors - 1)
    let height = (relativeHeight / verticalRangeMeters + 1) / 2
    let heightBand = Int((min(max(height, 0), 0.999999) * Float(heightBands)).rounded(.down))
    return ArCoverageSector(
      azimuthIndex: azimuthIndex, heightBand: heightBand,
      azimuthCenterDegrees: center(azimuthIndex), azimuthSectorCount: azimuthSectors)
  }

  /// The nearest uncovered sector, preferring the current direction.
  func nextUncovered(azimuthDegrees: Float? = nil, heightBand: Int? = nil) -> ArCoverageSector? {
    let azimuth = azimuthDegrees.map { Self.normalized(Double($0)) }
    let height = heightBand.map { min(max($0, 0), heightBands - 1) }
    var nearest: (sector: ArCoverageSector, distance: Float)?
    // In the order of their numbers, so the first of two equally near ones wins.
    for index in 0..<totalSectors where !coveredSectors.contains(index) {
      let band = index / azimuthSectors
      let azimuthIndex = index % azimuthSectors
      let angle = azimuth.map { Self.circularDistance($0, center(azimuthIndex)) } ?? 0
      let distance = angle + Float(height.map { abs(band - $0) } ?? 0) * 30
      if let nearest, nearest.distance <= distance { continue }
      let sector = ArCoverageSector(
        azimuthIndex: azimuthIndex, heightBand: band, azimuthCenterDegrees: center(azimuthIndex),
        azimuthSectorCount: azimuthSectors)
      nearest = (sector, distance)
    }
    return nearest?.sector
  }

  private func center(_ azimuthIndex: Int) -> Float {
    (Float(azimuthIndex) + 0.5) * Self.turn / Float(azimuthSectors)
  }

  static func relativePose(_ anchor: ArPlantAnchor, _ point: ArWorldPoint) -> ArRelativePose? {
    if !anchor.point.finite || !point.finite { return nil }
    let dx = point.x - anchor.point.x
    let dy = point.y - anchor.point.y
    let dz = point.z - anchor.point.z
    let horizontal = hypot(Double(dx), Double(dz))
    let distance = Float(hypot(horizontal, Double(dy)))
    if !distance.isFinite || distance <= 0 { return nil }
    return ArRelativePose(
      azimuthDegrees: azimuth(dx, dz),
      elevationDegrees: Float(atan2(Double(dy), horizontal) * 180 / .pi),
      distanceMeters: distance)
  }

  private static func azimuth(_ dx: Float, _ dz: Float) -> Float {
    normalized(atan2(Double(dx), -Double(dz)) * 180 / .pi)
  }

  private static func normalized(_ degrees: Double) -> Float {
    let turn = Double(turn)
    return Float(
      (degrees.truncatingRemainder(dividingBy: turn) + turn).truncatingRemainder(dividingBy: turn))
  }

  private static func circularDistance(_ first: Float, _ second: Float) -> Float {
    let difference = abs(first - second).truncatingRemainder(dividingBy: turn)
    return min(difference, turn - difference)
  }
}

enum ArDirection: Equatable { case find, tracking, range, left, right, higher, lower, covered }

/// The walk around the plant. It guides the user and draws the rings, but no ring has to be full.
struct ArProgress: Equatable {
  var direction: ArDirection
  var covered: Set<Int>
  var total: Int
  var current: Int?
  var target: Int?
}

/// One per AR pass.
struct ArScanGuide {
  private var grid = ArCoverageGrid()
  private var anchored = false

  /// Do not mix 2D evidence or stale poses into a pass while acquiring or recovering tracking.
  func pose(_ anchor: ArPlantAnchor?, _ camera: ArWorldPoint?) -> LeafPose? {
    guard let anchor, let camera, let sector = grid.sector(anchor, camera),
      let relative = ArCoverageGrid.relativePose(anchor, camera)
    else { return nil }
    return LeafPose(
      azimuthDegrees: relative.azimuthDegrees, distanceMeters: relative.distanceMeters,
      cameraSector: sector.index, elevationDegrees: relative.elevationDegrees)
  }

  /// `visible`: there are leaves in view. Before the automatic anchor there is only one thing to
  /// do: keep the plant in view.
  mutating func observe(_ anchor: ArPlantAnchor?, _ camera: ArWorldPoint?, visible: Bool)
    -> ArProgress
  {
    if anchor != nil { anchored = true }
    if !anchored { return status(.find) }
    guard let anchor, let camera else { return status(.tracking) }
    guard let current = grid.sector(anchor, camera) else { return status(.range) }
    if !visible { return status(.find, current.index) }
    grid.observe(anchor, camera)
    guard let azimuth = ArCoverageGrid.relativePose(anchor, camera)?.azimuthDegrees else {
      return status(.tracking)
    }
    guard let next = grid.nextUncovered(azimuthDegrees: azimuth, heightBand: current.heightBand)
    else { return status(.covered, current.index) }
    // From the camera looking towards the anchor, increasing azimuth moves screen-left.
    let delta =
      (next.azimuthCenterDegrees - azimuth + 540).truncatingRemainder(dividingBy: 360) - 180
    let move: ArDirection
    if next.heightBand > current.heightBand && abs(delta) <= 30 {
      move = .higher
    } else if next.heightBand < current.heightBand && abs(delta) <= 30 {
      move = .lower
    } else {
      move = delta > 0 ? .left : .right
    }
    return status(move, current.index, next.index)
  }

  private func status(_ direction: ArDirection, _ current: Int? = nil, _ target: Int? = nil)
    -> ArProgress
  {
    ArProgress(
      direction: direction, covered: grid.coveredSectors, total: grid.totalSectors,
      current: current, target: target)
  }
}

/// A point in the upright camera image, normalized to 0...1.
struct AnchorPoint: Equatable {
  var x: Float
  var y: Float
}

/// Says when to hit-test for the plant's anchor, and where. It aims at the leaf closest to the
/// middle of all leaves, because a point between leaves can hit the wall behind them. When that
/// finds no surface, the next try takes the middle of the frame.
struct ArAutoAnchor {
  private var nextAt = 0
  private var attempts = 0

  /// Nil while there is nothing to do. A lost anchor starts the search again.
  mutating func point(_ now: Int, tracking: Bool, anchored: Bool, leaves: [Box]) -> AnchorPoint? {
    if anchored { attempts = 0 }
    if anchored || !tracking || leaves.isEmpty || now < nextAt { return nil }
    nextAt = now + LiveTuning.ANCHOR_RETRY_MS
    attempts += 1
    if attempts % 2 == 0 { return AnchorPoint(x: 0.5, y: 0.5) }
    let x = leaves.reduce(0.0) { $0 + Double($1.centerX) } / Double(leaves.count)
    let y = leaves.reduce(0.0) { $0 + Double($1.centerY) } / Double(leaves.count)
    var nearest = leaves[0]
    var distance = Double.infinity
    for leaf in leaves {
      let away = hypot(Double(leaf.centerX) - x, Double(leaf.centerY) - y)
      if away < distance { (nearest, distance) = (leaf, away) }
    }
    return AnchorPoint(x: nearest.centerX, y: nearest.centerY)
  }
}

/// Depth and calibration of one camera frame, in the sensor's own orientation. ARKit's scene
/// depth covers exactly the camera image. No depth data leaves memory.
struct ArDepthSnapshot {
  let width: Int
  let height: Int
  /// Millimetres along the optical axis, row by row. 0 where there is no reading.
  let samples: [UInt16]
  /// Column by column, as ARKit's `camera.transform`.
  let cameraToWorld: [Float]
  /// Focal length x and y, then principal point x and y, as shares of the camera image's sides.
  let intrinsics: [Float]
  /// Degrees clockwise that turn the camera image upright.
  let rotation: Int

  /// Nil when the calibration cannot be used. A phone without a depth sensor has no snapshot.
  /// `metres` reads the depth at a column and a row.
  init?(
    width: Int, height: Int, cameraToWorld: [Float], intrinsics: [Float], rotation: Int,
    metres: (Int, Int) -> Float
  ) {
    guard (1...1024).contains(width), (1...1024).contains(height), cameraToWorld.count == 16,
      intrinsics.count == 4, intrinsics.allSatisfy(\.isFinite), intrinsics[0] > 0,
      intrinsics[1] > 0
    else { return nil }
    var samples = [UInt16]()
    samples.reserveCapacity(width * height)
    for y in 0..<height {
      for x in 0..<width {
        let millimetres = metres(x, y) * 1_000
        // NaN and everything beyond the range count as no reading.
        samples.append((1...65_000).contains(millimetres) ? UInt16(millimetres) : 0)
      }
    }
    self.init(
      width: width, height: height, samples: samples, cameraToWorld: cameraToWorld,
      intrinsics: intrinsics, rotation: rotation)
  }

  init(
    width: Int, height: Int, samples: [UInt16], cameraToWorld: [Float], intrinsics: [Float],
    rotation: Int
  ) {
    self.width = width
    self.height = height
    self.samples = samples
    self.cameraToWorld = cameraToWorld
    self.intrinsics = intrinsics
    self.rotation = rotation
  }

  func position(_ box: Box) -> ArWorldPoint? {
    if !box.valid { return nil }
    let cx = (box.left + box.right) / 2
    let cy = (box.top + box.bottom) / 2
    let inside: Range<Float> = 0..<1
    var distances = [Int]()
    for dy in -1...1 {
      for dx in -1...1 {
        let (x, y) = raw(cx + Float(dx) * box.width * 0.12, cy + Float(dy) * box.height * 0.12)
        if !inside.contains(x) || !inside.contains(y) { continue }
        let mm = Int(samples[Int(y * Float(height)) * width + Int(x * Float(width))])
        if (200...3_000).contains(mm) { distances.append(mm) }
      }
    }
    // Reject mixed depths at occlusion edges. The median resists an isolated outlier.
    let count = distances.count
    if count < 7 { return nil }
    distances.sort()
    if distances[count - 2] - distances[1] > 35 { return nil }
    let (x, y) = raw(cx, cy)
    let z = Float(distances[count / 2]) * 0.001
    let localX = (x - intrinsics[2]) * z / intrinsics[0]
    let localY = (intrinsics[3] - y) * z / intrinsics[1]
    let m = cameraToWorld
    // The optical axis points along local -z. Depth is axial distance.
    func axis(_ i: Int) -> Float { m[i] * localX + m[i + 4] * localY - m[i + 8] * z + m[i + 12] }
    let point = ArWorldPoint(x: axis(0), y: axis(1), z: axis(2))
    return point.finite ? point : nil
  }

  /// Tests the old centre in the current camera image, in the same coordinates as the detector.
  func reprojectsInside(_ point: ArWorldPoint, _ detection: Box) -> Bool {
    guard let (u, v) = project(point) else { return false }
    return abs(u - (detection.left + detection.right) / 2) <= detection.width * 0.25
      && abs(v - (detection.top + detection.bottom) / 2) <= detection.height * 0.25
  }

  /// Where a point in space lies in the upright image, normalized. Nil behind the camera.
  func project(_ point: ArWorldPoint) -> (x: Float, y: Float)? {
    let m = cameraToWorld
    let x = point.x - m[12]
    let y = point.y - m[13]
    let z = point.z - m[14]
    func dot(_ i: Int) -> Float { m[i] * x + m[i + 1] * y + m[i + 2] * z }
    let depth = -dot(8)
    if !point.finite || depth <= 0 { return nil }
    let rawX = intrinsics[2] + dot(0) * intrinsics[0] / depth
    let rawY = intrinsics[3] - dot(4) * intrinsics[1] / depth
    switch rotation {
    case 90: return (1 - rawY, rawX)
    case 180: return (1 - rawX, 1 - rawY)
    case 270: return (rawY, 1 - rawX)
    default: return (rawX, rawY)
    }
  }

  func relativePose(_ point: ArWorldPoint) -> LeafPose? {
    let camera = ArWorldPoint(x: cameraToWorld[12], y: cameraToWorld[13], z: cameraToWorld[14])
    guard let pose = ArCoverageGrid.relativePose(ArPlantAnchor(point: point), camera) else {
      return nil
    }
    return LeafPose(
      azimuthDegrees: pose.azimuthDegrees, distanceMeters: pose.distanceMeters, leafRelative: true,
      elevationDegrees: pose.elevationDegrees)
  }

  private func raw(_ u: Float, _ v: Float) -> (Float, Float) {
    switch rotation {
    case 90: return (v, 1 - u)
    case 180: return (1 - u, 1 - v)
    case 270: return (1 - v, u)
    default: return (u, v)
    }
  }
}
