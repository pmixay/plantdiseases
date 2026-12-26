import Foundation

enum LiveRotation: Int { case upright, clockwise, upsideDown, counterclockwise }

/// Integer bounds in the upright image, before scaling. nil selects the entire image.
struct LiveRegion: Equatable {
  let x, y, width, height: Int
}

struct LiveGeometry: Equatable {
  let width, height: Int
  let region: LiveRegion
  let side, scaledWidth, scaledHeight, left, top: Int
  let verticalFirst: Bool

  init(width: Int, height: Int, region: LiveRegion?, side: Int = 640, aqua: AquaProfile? = nil) throws {
    let r = region ?? LiveRegion(x: 0, y: 0, width: width, height: height)
    guard (1...4096).contains(width), (1...4096).contains(height),
      (1...width).contains(r.width), (1...height).contains(r.height),
      (0...(width - r.width)).contains(r.x), (0...(height - r.height)).contains(r.y),
      side == (aqua?.inputSize ?? 640)
    else { throw APIError.invalid }
    self.width = width
    self.height = height
    self.region = r
    self.side = side
    if let aqua {
      let target = aqua.resizedSize(width: r.width, height: r.height)
      scaledWidth = target.width
      scaledHeight = target.height
      left = -AquaProfile.centerCropOffset(target.width, side)
      top = -AquaProfile.centerCropOffset(target.height, side)
    } else {
      let scale = Double(side) / Double(max(r.width, r.height))
      scaledWidth = max(1, Int((Double(r.width) * scale).rounded(.toNearestOrEven)))
      scaledHeight = max(1, Int((Double(r.height) * scale).rounded(.toNearestOrEven)))
      left = (side - scaledWidth) / 2
      top = (side - scaledHeight) / 2
    }
    let shrink = r.height - scaledHeight
    verticalFirst = shrink > 0 && shrink > (r.width - scaledWidth) * 2
  }

  func restore(_ row: LiveRow) -> LiveBox? {
    func project(_ value: Float, _ offset: Int, _ scaled: Int, _ start: Int, _ span: Int, _ full: Int) -> Float {
      let fraction = min(1, max(0, (value - Float(offset)) / Float(scaled)))
      return (Float(start) + fraction * Float(span)) / Float(full)
    }
    let x1 = project(row.cx - row.w / 2, left, scaledWidth, region.x, region.width, width)
    let x2 = project(row.cx + row.w / 2, left, scaledWidth, region.x, region.width, width)
    let y1 = project(row.cy - row.h / 2, top, scaledHeight, region.y, region.height, height)
    let y2 = project(row.cy + row.h / 2, top, scaledHeight, region.y, region.height, height)
    guard x2 > x1, y2 > y1 else { return nil }
    return LiveBox(left: x1, top: y1, right: x2, bottom: y2, score: row.score)
  }
}

struct LiveRow {
  let cx, cy, w, h, score: Float

  // The graph integrates the four DFL distributions. Only cell centres and
  // distances in stride units remain. ONNX rows run x first, then y, then level.
  static func decode(cell: Int, stride: Int, l: Float, t: Float, r: Float, b: Float, score: Float) -> LiveRow {
    let side = 640 / stride
    let x = Float(cell % side) + 0.5
    let y = Float(cell / side) + 0.5
    let s = Float(stride)
    return LiveRow(cx: (x + (r - l) / 2) * s, cy: (y + (b - t) / 2) * s,
                   w: (l + r) * s, h: (t + b) * s, score: score)
  }

  func agrees(_ expected: UnsafeBufferPointer<Float>, at i: Int, threshold: Float) -> Bool {
    func close(_ value: Float, _ ref: Float) -> Bool { abs(value - ref) <= 2 + 0.01 * abs(ref) }
    return close(cx, expected[i]) && close(cy, expected[i + 1])
      && close(w, expected[i + 2]) && close(h, expected[i + 3])
      && abs(score - expected[i + 4]) <= 0.01 && (score >= threshold) == (expected[i + 4] >= threshold)
  }
}

struct LiveBox: Equatable, Codable {
  let left, top, right, bottom, score: Float

  func iou(_ other: LiveBox) -> Float {
    let w = max(0, min(right, other.right) - max(left, other.left))
    let h = max(0, min(bottom, other.bottom) - max(top, other.top))
    let area = (right - left) * (bottom - top)
    let otherArea = (other.right - other.left) * (other.bottom - other.top)
    let union = area + otherArea - w * h
    return union > 0 ? w * h / union : 0
  }
}

/// One instance per serial runner. Only accepted boxes escape the scratch space.
final class LiveDecoder {
  let thresholds: LiveThresholds
  private var candidates = [LiveBox]()

  init(_ thresholds: LiveThresholds) {
    self.thresholds = thresholds
    candidates.reserveCapacity(8400)
  }

  func reset() { candidates.removeAll(keepingCapacity: true) }

  func accept(_ row: LiveRow, geometry: LiveGeometry) throws {
    guard (0...1).contains(row.score), row.cx.isFinite, row.cy.isFinite, row.w.isFinite, row.h.isFinite
    else { throw APIError.invalid }
    if row.score >= thresholds.score, row.w > 0, row.h > 0, let box = geometry.restore(row) {
      candidates.append(box)
    }
  }

  func finish() -> [LiveBox] {
    candidates.sort { $0.score > $1.score }
    var result = [LiveBox]()
    for box in candidates where !result.contains(where: { box.iou($0) > thresholds.iou }) {
      result.append(box)
      if result.count == thresholds.limit { break }
    }
    return result
  }
}
