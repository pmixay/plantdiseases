import Foundation

struct LeafTiles {
  let width, height: Int
  var parts: [LiveRegion] {
    let w = height * 10 >= width * 17 ? width : (width * 5 + 4) / 9
    let h = width * 10 >= height * 17 ? height : (height * 5 + 4) / 9
    let xs = width == w ? [0] : [0, width - w]
    let ys = height == h ? [0] : [0, height - h]
    return ys.flatMap { y in xs.map { LiveRegion(x: $0, y: y, width: w, height: h) } }
  }

  func useful(_ boxes: [LiveBox]) -> Bool {
    boxes.isEmpty || boxes.count >= 6 || boxes.contains {
      max($0.width * Float(width), $0.height * Float(height)) < 0.12 * Float(max(width, height))
    }
  }

  /// The runtime projects each tile into the whole upright image before NMS.
  func merge(_ whole: [LiveBox], _ tiles: [(LiveRegion, [LiveBox])], iou: Float) -> [LiveBox] {
    var candidates = whole
    for (r, boxes) in tiles {
      for b in boxes where b.valid {
        if r.x > 0 && b.left * Float(width) <= Float(r.x + 1) { continue }
        if r.y > 0 && b.top * Float(height) <= Float(r.y + 1) { continue }
        if r.x + r.width < width && b.right * Float(width) >= Float(r.x + r.width - 1) { continue }
        if r.y + r.height < height && b.bottom * Float(height) >= Float(r.y + r.height - 1) { continue }
        candidates.append(b)
      }
    }
    var result = [LiveBox]()
    for b in candidates.sorted(by: { $0.score > $1.score }) {
      if !result.contains(where: { $0.iou(b) > iou }) { result.append(b) }
      if result.count == 64 { break }
    }
    return result
  }
}

struct LeafTileRule {
  private var updates = 0, cursor = 0
  mutating func next(_ grid: LeafTiles, last: [LiveBox], heat: Int, slow: Bool) -> [LiveRegion] {
    updates += 1
    let helps = grid.useful(last)
    let every: Int
    if heat >= 2 { every = helps ? 6 : 24 }
    else if heat == 1 { every = helps ? 3 : 12 }
    else if last.isEmpty || (helps && slow) { every = 2 }
    else { every = helps ? 1 : 8 }
    guard updates >= every else { return [] }
    updates = 0
    let parts = grid.parts
    defer { cursor += 1 }
    return [parts[cursor % parts.count]]
  }
}

/// Compare sparse patches on a downsampled 96 x 72 landscape Y plane. Fit a shared
/// translation and radial scale. Textureless patches cannot vote for movement.
enum LeafMotion {
  static let width = 96, height = 72
  static func estimate(_ previous: [UInt8], _ next: [UInt8]) -> LeafShift? {
    guard previous.count == width * height, next.count == previous.count else { return nil }
    var matches = [(x: Float, y: Float, u: Float, v: Float)]()
    for cy in [16, 36, 56] {
      for cx in [16, 37, 59, 80] {
        let start = (cy - 6) * width + cx - 6
        var energy = 0
        for y in 0..<6 {
          for x in 0..<6 {
            let i = start + 2 * (y * width + x)
            energy += abs(Int(previous[i]) - Int(previous[i + 2]))
          }
        }
        if energy < 144 { continue }
        func cost(_ dx: Int, _ dy: Int) -> Int {
          var sum = 0
          let offset = dy * width + dx
          for y in 0..<6 {
            for x in 0..<6 {
              let i = start + 2 * (y * width + x)
              sum += abs(Int(previous[i]) - Int(next[i + offset]))
            }
          }
          return sum
        }
        var x = 0, y = 0, best = cost(0, 0)
        for step in [4, 2, 1] {
          let ox = x, oy = y
          for dy in [oy - step, oy, oy + step] {
            for dx in [ox - step, ox, ox + step] {
              let value = cost(dx, dy)
              if value < best { x = dx; y = dy; best = value }
            }
          }
        }
        guard best < max(360, energy) else { continue }
        func refine(_ a: Int, _ b: Int) -> Float {
          let curvature = a + b - 2 * best
          return best > 0 && curvature > 0 ? min(0.5, max(-0.5, Float(a - b) / Float(2 * curvature))) : 0
        }
        let dx = Float(x) + refine(cost(x-1, y), cost(x+1, y))
        let dy = Float(y) + refine(cost(x, y-1), cost(x, y+1))
        matches.append((Float(cx-48), Float(cy-36), dx, dy))
      }
    }
    guard matches.count >= 3 else { return nil }
    let mx = matches.map(\.u).sorted()[matches.count / 2]
    let my = matches.map(\.v).sorted()[matches.count / 2]
    let inliers = matches.filter { abs($0.u - mx) <= 3 && abs($0.v - my) <= 3 }
    guard inliers.count >= 3, inliers.count * 2 >= matches.count else { return nil }
    var dot: Float = 0, norm: Float = 0, dx: Float = 0, dy: Float = 0
    for p in inliers {
      dot += p.x * (p.u - mx) + p.y * (p.v - my)
      norm += p.x * p.x + p.y * p.y
    }
    let zoom = min(0.1, max(-0.1, dot / max(1, norm)))
    for p in inliers { dx += p.u - zoom * p.x; dy += p.v - zoom * p.y }
    // Sensor to portrait, clockwise.
    return LeafShift(dx: -dy / Float(inliers.count * height), dy: dx / Float(inliers.count * width), scale: 1 + zoom)
  }
}

enum LeafDepth {
  /// The densest 4 cm cluster must account for at least 60 percent of valid depths.
  static func consensus(_ values: UnsafeMutableBufferPointer<Float>) -> Float? {
    guard values.count >= 3 else { return nil }
    var sorted = values
    sorted.sort()
    var start = 0, first = 0, best = 0
    for end in sorted.indices {
      while first < end && sorted[end] - sorted[first] > 0.04 { first += 1 }
      let length = end - first + 1
      if length > best { start = first; best = length }
    }
    guard best >= 3, best * 10 >= sorted.count * 6 else { return nil }
    return sorted[start + best / 2]
  }
}

enum LeafAppearance {
  /// The 9 by 8 block means are in portrait order, even though luma is
  /// downsampled in sensor order. This avoids an intermediate rotated raster.
  static func hash(_ pixels: [UInt8], width: Int, height: Int) -> UInt64? {
    guard width >= 8, height >= 9, pixels.count >= width * height else { return nil }
    return withUnsafeTemporaryAllocation(of: Int.self, capacity: 144) { cells in
      cells.initialize(repeating: 0)
      for y in 0..<height {
        let column = (height - 1 - y) * 9 / height
        for x in 0..<width {
          let i = x * 8 / width * 9 + column
          cells[i] += Int(pixels[y * width + x])
          cells[72 + i] += 1
        }
      }
      var hash: UInt64 = 0
      for i in 0..<64 {
        let left = i + i / 8
        if cells[left] / cells[72 + left] > cells[left + 1] / cells[73 + left] {
          hash |= UInt64(1) << i
        }
      }
      return hash
    }
  }
}

/// Device motion and camera exposure times are both measured from boot.
struct LeafAim {
  private var samples = [(time: Int, view: LeafAttitude)]()

  private var conjugate = false

  mutating func add(_ view: LeafAttitude, at time: Int) {
    if let last = samples.last, time - last.time < 15 { return }
    // With Z vertical, the measured gravity must turn into (0, 0, -1).
    // Remember the direction even when a flat phone cannot distinguish the two rotations.
    if abs(view.gravityZ - view.inverse.gravityZ) > 0.1 {
      conjugate = view.inverse.gravityZ < view.gravityZ
    }
    samples.append((time, conjugate ? view.inverse : view))
    if samples.count > 128 { samples.removeFirst() }
  }

  func at(_ time: Int) -> LeafAttitude? {
    guard let near = samples.min(by: { abs($0.time - time) < abs($1.time - time) }),
      abs(near.time - time) <= 100 else { return nil }
    return near.view
  }
}

struct LeafAttitude {
  let w, x, y, z: Float
  let gravity: LeafPoint
  var zoom: Float = 1

  var inverse: Self { Self(w: w, x: -x, y: -y, z: -z, gravity: gravity, zoom: zoom) }
  var gravityZ: Float { turn(gravity.x, gravity.y, gravity.z).z }

  /// Hamilton rotation of a device vector into the room.
  private func turn(_ a: Float, _ b: Float, _ c: Float) -> LeafPoint {
    let i = y*c - z*b + w*a, j = z*a - x*c + w*b, k = x*b - y*a + w*c
    return LeafPoint(a + 2*(y*k - z*j), b + 2*(z*i - x*k), c + 2*(x*j - y*i))
  }

  func sight(_ box: LiveBox, aspect: Float) -> LeafPose {
    let reach = tan(32.5 * Float.pi / 180) * min(1, 0.75 / aspect) / zoom
    let right = (box.x - 0.5) * 2 * reach * aspect
    let up = (0.5 - box.y) * 2 * reach
    // The rear camera sees along -Z. Reverse the ray to look from the leaf to the phone.
    let from = turn(-right, -up, 1)
    let radius = hypot(from.x, from.y)
    return LeafPose(angle: atan2(from.y, from.x) * 180 / .pi, distance: 1, relativeToLeaf: true,
                    elevation: atan2(from.z, radius) * 180 / .pi)
  }
}
