import Foundation

// The pixels of one camera image and what the pass measures in them (Android's `QualityView` and
// the pure half of `LiveFrameAnalyzer`).

/// The upright camera image of one update, borrowed for the length of a call. A pixel is
/// 0xAARRGGBB, which is how a `kCVPixelFormatType_32BGRA` buffer reads as native integers, so its
/// locked base address serves as it is. `stride` is the length of a row in pixels.
struct UprightImage {
  let base: UnsafePointer<UInt32>
  let width: Int
  let height: Int
  let stride: Int

  init(_ base: UnsafePointer<UInt32>, width: Int, height: Int, stride: Int? = nil) {
    precondition(width > 0 && height > 0 && (stride ?? width) >= width)
    self.base = base
    self.width = width
    self.height = height
    self.stride = stride ?? width
  }

  /// Lends an array as an image.
  static func of<Result>(
    _ pixels: [UInt32], _ width: Int, _ height: Int, _ body: (UprightImage) throws -> Result
  ) rethrows -> Result {
    precondition(pixels.count >= width * height)
    return try pixels.withUnsafeBufferPointer {
      try body(UprightImage($0.baseAddress!, width: width, height: height))
    }
  }
}

/// Whole pixels of an image.
struct PixelArea: Equatable {
  let left: Int
  let top: Int
  let width: Int
  let height: Int

  /// The pixels a normalized box touches, at least one and never outside the image.
  init(_ box: Box, _ imageWidth: Int, _ imageHeight: Int) {
    left = min(max(Int(box.left * Float(imageWidth)), 0), imageWidth - 1)
    top = min(max(Int(box.top * Float(imageHeight)), 0), imageHeight - 1)
    let right = Int((box.right * Float(imageWidth)).rounded(.up))
    let bottom = Int((box.bottom * Float(imageHeight)).rounded(.up))
    width = min(max(right, left + 1), imageWidth) - left
    height = min(max(bottom, top + 1), imageHeight) - top
  }

  /// This area no longer than `maxSide`, in the same proportions.
  func fitted(_ maxSide: Int) -> (width: Int, height: Int) {
    let scale = min(1, Float(maxSide) / Float(max(width, height)))
    return (max(liveRound(Float(width) * scale), 1), max(liveRound(Float(height) * scale), 1))
  }
}

/// Pixels to cut out around a leaf, and the leaf's normalized box inside them. The narrow margin
/// keeps neighbours out: the server votes over everything in a photo, so a wide frame could not
/// be tied to a single leaf.
struct LeafCrop {
  private static let margin: Float = 0.10

  let area: PixelArea
  let target: Box

  init(_ box: Box, _ imageWidth: Int, _ imageHeight: Int) {
    let marginX = box.width * Self.margin
    let marginY = box.height * Self.margin
    let area = PixelArea(
      Box(
        left: box.left - marginX, top: box.top - marginY, right: box.right + marginX,
        bottom: box.bottom + marginY), imageWidth, imageHeight)
    func share(_ value: Float, _ side: Int, _ start: Int, _ length: Int) -> Float {
      min(max((value * Float(side) - Float(start)) / Float(length), 0), 1)
    }
    self.area = area
    target = Box(
      left: share(box.left, imageWidth, area.left, area.width),
      top: share(box.top, imageHeight, area.top, area.height),
      right: share(box.right, imageWidth, area.left, area.width),
      bottom: share(box.bottom, imageHeight, area.top, area.height))
  }
}

/// Pillow's bilinear resize of one region of an image, with the arithmetic of `PilResize` (which
/// the tests hold it to). A plan keeps the weights and the storage for a fixed geometry, and it
/// reads the region in place. For one thread.
final class ResizePlan {
  // Resample.c: PRECISION_BITS = 32 - 8 - 2.
  private static let precisionBits: Int32 = 22
  private static let half: Int32 = 1 << (precisionBits - 1)

  private let width: Int
  private let height: Int
  private let outWidth: Int
  private let outHeight: Int
  private let across: Kernel?
  private let down: Kernel?
  /// Resample.c: "If height is being scaled down more than twice the amount the width is, run the
  /// vertical pass first".
  private let downFirst: Bool
  private var middle: [UInt32]
  private var output: [UInt32]
  private var sums: [Int32]

  init(_ width: Int, _ height: Int, _ outWidth: Int, _ outHeight: Int) {
    precondition(width > 0 && height > 0 && outWidth > 0 && outHeight > 0)
    self.width = width
    self.height = height
    self.outWidth = outWidth
    self.outHeight = outHeight
    across = width == outWidth ? nil : Kernel(width, outWidth)
    down = height == outHeight ? nil : Kernel(height, outHeight)
    downFirst = height > outHeight && height - outHeight > (width - outWidth) * 2
    let between = downFirst ? width * outHeight : outWidth * height
    middle = [UInt32](repeating: 0, count: across == nil || down == nil ? 0 : between)
    output = [UInt32](repeating: 0, count: outWidth * outHeight)
    sums = [Int32](repeating: 0, count: 3 * (downFirst ? width : outWidth))
  }

  /// `x` and `y` are the region's corner in the image.
  func resize(_ image: UprightImage, x: Int = 0, y: Int = 0) -> [UInt32] {
    precondition(x >= 0 && y >= 0 && x + width <= image.width && y + height <= image.height)
    let source = image.base + y * image.stride + x
    output.withUnsafeMutableBufferPointer { output in
      middle.withUnsafeMutableBufferPointer { middle in
        sums.withUnsafeMutableBufferPointer { sums in
          let out = output.baseAddress!
          switch (across, down) {
          case (nil, nil):
            for row in 0..<height {
              (out + row * width).update(from: source + row * image.stride, count: width)
            }
          case (let across?, nil):
            Self.rows(source, image.stride, height, across, out)
          case (nil, let down?):
            Self.columns(source, image.stride, width, down, sums, out)
          case (let across?, let down?):
            let between = middle.baseAddress!
            if downFirst {
              Self.columns(source, image.stride, width, down, sums, between)
              Self.rows(between, width, outHeight, across, out)
            } else {
              Self.rows(source, image.stride, height, across, between)
              Self.columns(between, outWidth, outWidth, down, sums, out)
            }
          }
        }
      }
    }
    return output
  }

  private static func rows(
    _ source: UnsafePointer<UInt32>, _ stride: Int, _ count: Int, _ kernel: Kernel,
    _ out: UnsafeMutablePointer<UInt32>
  ) {
    kernel.bounds.withUnsafeBufferPointer { bounds in
      kernel.weights.withUnsafeBufferPointer { weights in
        for row in 0..<count {
          let line = source + row * stride
          let target = out + row * kernel.outSize
          for x in 0..<kernel.outSize {
            let first = line + bounds[2 * x]
            var (r, g, b) = (half, half, half)
            for tap in 0..<bounds[2 * x + 1] {
              let pixel = first[tap]
              let weight = weights[x * kernel.size + tap]
              r &+= Int32(truncatingIfNeeded: pixel >> 16 & 255) &* weight
              g &+= Int32(truncatingIfNeeded: pixel >> 8 & 255) &* weight
              b &+= Int32(truncatingIfNeeded: pixel & 255) &* weight
            }
            target[x] = pack(r, g, b)
          }
        }
      }
    }
  }

  private static func columns(
    _ source: UnsafePointer<UInt32>, _ stride: Int, _ width: Int, _ kernel: Kernel,
    _ sums: UnsafeMutableBufferPointer<Int32>, _ out: UnsafeMutablePointer<UInt32>
  ) {
    let red = sums.baseAddress!
    let green = red + width
    let blue = green + width
    for y in 0..<kernel.outSize {
      red.update(repeating: half, count: 3 * width)
      let first = source + kernel.bounds[2 * y] * stride
      for tap in 0..<kernel.bounds[2 * y + 1] {
        let weight = kernel.weights[y * kernel.size + tap]
        let line = first + tap * stride
        for x in 0..<width {
          let pixel = line[x]
          red[x] &+= Int32(truncatingIfNeeded: pixel >> 16 & 255) &* weight
          green[x] &+= Int32(truncatingIfNeeded: pixel >> 8 & 255) &* weight
          blue[x] &+= Int32(truncatingIfNeeded: pixel & 255) &* weight
        }
      }
      let target = out + y * width
      for x in 0..<width { target[x] = pack(red[x], green[x], blue[x]) }
    }
  }

  private static func pack(_ r: Int32, _ g: Int32, _ b: Int32) -> UInt32 {
    0xFF00_0000 | clip(r) << 16 | clip(g) << 8 | clip(b)
  }

  private static func clip(_ sum: Int32) -> UInt32 {
    UInt32(truncatingIfNeeded: min(max(sum >> precisionBits, 0), 255))
  }

  /// Resample.c `precompute_coeffs` and `normalize_coeffs_8bpc` for the bilinear filter.
  private struct Kernel {
    let outSize: Int
    let size: Int
    private(set) var bounds: [Int]
    private(set) var weights: [Int32]

    init(_ inSize: Int, _ outSize: Int) {
      self.outSize = outSize
      let scale = Double(inSize) / Double(outSize)
      // The bilinear filter's support is 1, widened when shrinking.
      let support = max(scale, 1)
      size = Int(support.rounded(.up)) * 2 + 1
      bounds = []
      weights = [Int32](repeating: 0, count: outSize * size)
      for x in 0..<outSize {
        let center = (Double(x) + 0.5) * scale
        let start = max(Int(center - support + 0.5), 0)
        let taps = min(Int(center + support + 0.5), inSize) - start
        let raw = (0..<taps).map {
          max(1 - abs((Double($0 + start) - center + 0.5) * (1 / support)), 0)
        }
        let total = raw.reduce(0, +)
        for (tap, value) in raw.enumerated() {
          // Bilinear weights are never negative: round half up.
          let normalized = total == 0 ? value : value / total
          weights[x * size + tap] = Int32(0.5 + normalized * Double(1 << precisionBits))
        }
        bounds += [start, taps]
      }
    }
  }
}

/// A leaf crop at the scale of the blur gate, shrunk as the server's `_variance_of_laplacian`
/// shrinks it: Pillow's antialiased filter and truncated sides. One unfiltered bilinear step would
/// keep the sensor noise, and noise reads as sharpness.
struct QualityView {
  let pixels: [UInt32]
  let width: Int
  let height: Int

  init(pixels: [UInt32], width: Int, height: Int) {
    precondition(width > 0 && height > 0 && pixels.count >= width * height)
    self.pixels = pixels
    self.width = width
    self.height = height
  }

  init(_ image: UprightImage, _ area: PixelArea) {
    let side = max(area.width, area.height)
    var (w, h) = (area.width, area.height)
    if side > BlurGate.maxSide {
      let scale = Double(BlurGate.maxSide) / Double(side)
      w = max(Int(Double(w) * scale), 1)
      h = max(Int(Double(h) * scale), 1)
    }
    pixels = ResizePlan(area.width, area.height, w, h).resize(image, x: area.left, y: area.top)
    width = w
    height = h
  }

  /// Mean luma in 0...1.
  var exposure: Float {
    let sum = pixels.withUnsafeBufferPointer { pixels in
      (0..<width * height).reduce(0) { $0 + Self.luma(pixels[$1]) }
    }
    return Float(sum) / (255 * Float(width * height))
  }

  static func luma(_ pixel: UInt32) -> Int {
    Int((77 * (pixel >> 16 & 255) + 150 * (pixel >> 8 & 255) + 29 * (pixel & 255)) >> 8)
  }

  /// The blur gate's statistic (Android's `BlurGate.laplacianVariance`): PIL's grey, then the
  /// variance of the 4-neighbour Laplacian inside the picture.
  var variance: Double {
    if width < 3 || height < 3 { return 0 }
    let gray = pixels.withUnsafeBufferPointer { pixels in
      (0..<width * height).map { i -> Int32 in
        let pixel = pixels[i]
        let red = (pixel >> 16 & 255) * 19595
        let green = (pixel >> 8 & 255) * 38470
        return Int32(truncatingIfNeeded: (red + green + (pixel & 255) * 7471 + 32768) >> 16)
      }
    }
    var sum = 0
    var squares = 0
    gray.withUnsafeBufferPointer { gray in
      for y in 1..<(height - 1) {
        for x in 1..<(width - 1) {
          let i = y * width + x
          let around = gray[i - width] + gray[i + width] + gray[i - 1] + gray[i + 1]
          let value = Int(around - 4 * gray[i])
          sum += value
          squares += value * value
        }
      }
    }
    let count = Double((width - 2) * (height - 2))
    let mean = Double(sum) / count
    return Double(squares) / count - mean * mean
  }

  /// What the leaf looks like from here, in 64 bits. Average 9 x 8 tiles before comparing
  /// neighbours so pixel noise cannot cast extra votes. Nil for a view smaller than that.
  var differenceHash: Int64? {
    if width < 9 || height < 8 { return nil }
    var tiles = [Int](repeating: 0, count: 72)
    var counts = [Int](repeating: 0, count: 72)
    for y in 0..<height {
      let row = y * 8 / height * 9
      for x in 0..<width {
        let tile = row + x * 9 / width
        tiles[tile] += Self.luma(pixels[y * width + x])
        counts[tile] += 1
      }
    }
    var hash: UInt64 = 0
    for i in 0..<64 {
      let left = i + i / 8
      if tiles[left] / counts[left] > tiles[left + 1] / counts[left + 1] {
        hash |= 1 << UInt64(i)
      }
    }
    return Int64(bitPattern: hash)
  }
}

/// ARKit's camera image turned upright, as packed pixels for `UprightImage`. It gives two planes,
/// brightness and colour at half size, both in full range, and always lying on their side. The
/// storage serves the whole pass. For one thread.
final class UprightYuv {
  private(set) var pixels = [UInt32]()

  /// `rotation` is in degrees clockwise. A stride is the length of a row in bytes. The upright
  /// image has the sides swapped after a quarter turn.
  func convert(
    luma: UnsafePointer<UInt8>, lumaStride: Int, chroma: UnsafePointer<UInt8>, chromaStride: Int,
    width: Int, height: Int, rotation: Int
  ) {
    if pixels.count != width * height {
      pixels = [UInt32](repeating: 0, count: width * height)
    }
    // Where the first pixel of a row lands, and the way from there to the next one.
    let step = [90: height, 180: -1, 270: -height][rotation] ?? 1
    pixels.withUnsafeMutableBufferPointer { out in
      for row in 0..<height {
        let y = luma + row * lumaStride
        let c = chroma + (row / 2) * chromaStride
        var target: Int
        switch rotation {
        case 90: target = height - 1 - row
        case 180: target = width * height - 1 - row * width
        case 270: target = (width - 1) * height + row
        default: target = row * width
        }
        for column in 0..<width {
          let value = Int32(y[column]) << 16 + 1 << 15
          let cb = Int32(c[column & ~1]) - 128
          let cr = Int32(c[column | 1]) - 128
          // BT.601 in full range: 1.402, 0.344136, 0.714136 and 1.772 as shares of 65536.
          let red = Self.byte(value + 91881 * cr)
          let green = Self.byte(value - 22554 * cb - 46802 * cr)
          let blue = Self.byte(value + 116130 * cb)
          out[target] = 0xFF00_0000 | red << 16 | green << 8 | blue
          target += step
        }
      }
    }
  }

  private static func byte(_ value: Int32) -> UInt32 {
    UInt32(truncatingIfNeeded: min(max(value >> 16, 0), 255))
  }
}
