import Foundation

/// Pillow's 8-bit BILINEAR resize, `Image.resize(size, Image.BILINEAR)`, ported from
/// Android's `util/PilResize.kt` (itself from Pillow's `src/libImaging/Resample.c`): the same
/// triangle filter widened by the downscale factor, the same 22-bit fixed-point weights and
/// rounding, the same two passes with an 8-bit image between them, and the same rule for
/// which pass runs first.
///
/// This is the resize the Aqua student was trained, calibrated and evaluated with. Drawing a
/// large photo into the small model view in one Core Graphics step samples a few source
/// pixels and skips the rest, which aliases leaf texture into noise.
///
/// Input pixels are interleaved with `channels` bytes each (3 for RGB, 4 for RGBA with the
/// fourth byte ignored); the output is RGB. `PilResizeTests` pins the output to Pillow's.
enum PilResize {
  // Resample.c: PRECISION_BITS = 32 - 8 - 2.
  private static let precisionBits = 22
  private static let one = 1 << precisionBits
  private static let half = 1 << (precisionBits - 1)
  private static let clipMax = one << 8

  static func resize(
    _ pixels: [UInt8], channels: Int, width: Int, height: Int, outWidth: Int, outHeight: Int
  ) -> [UInt8] {
    precondition(width > 0 && height > 0 && outWidth > 0 && outHeight > 0, "sizes must be positive")
    precondition(channels >= 3 && pixels.count >= width * height * channels, "pixel buffer too small")
    // Resample.c: "If height is being scaled down more than twice the amount the width is,
    // run the vertical pass first".
    let shrink = height - outHeight
    let horizontalFirst = !(shrink > 0 && shrink > (width - outWidth) * 2)
    if horizontalFirst {
      let rows =
        outWidth != width
        ? horizontal(pixels, channels: channels, width: width, height: height, outWidth: outWidth)
        : rgb(pixels, channels: channels, count: width * height)
      return outHeight != height
        ? vertical(rows, channels: 3, width: outWidth, height: height, outHeight: outHeight) : rows
    }
    let columns =
      outHeight != height
      ? vertical(pixels, channels: channels, width: width, height: height, outHeight: outHeight)
      : rgb(pixels, channels: channels, count: width * height)
    return outWidth != width
      ? horizontal(columns, channels: 3, width: width, height: outHeight, outWidth: outWidth)
      : columns
  }

  /// One 8-bit plane with the same filter, for the blur statistic: the server measures it on a
  /// picture shrunk this way. Any sharper filter lets sensor noise count as focus.
  static func plane(
    _ pixels: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int,
    outWidth: Int, outHeight: Int, into out: inout [UInt8]
  ) {
    let across = Kernel(inSize: width, outSize: outWidth)
    let down = Kernel(inSize: height, outSize: outHeight)
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: outWidth * height) { rows in
      across.bounds.withUnsafeBufferPointer { bounds in
        across.weights.withUnsafeBufferPointer { weights in
          for y in 0..<height {
            let row = pixels + y * stride
            for x in 0..<outWidth {
              var sum = half
              let first = row + bounds[x * 2], base = x * across.size
              for i in 0..<bounds[x * 2 + 1] { sum += Int(first[i]) * weights[base + i] }
              rows[y * outWidth + x] = clip8(sum)
            }
          }
        }
      }
      for y in 0..<outHeight {
        let start = down.bounds[y * 2], taps = down.bounds[y * 2 + 1], base = y * down.size
        for x in 0..<outWidth {
          var sum = half
          for i in 0..<taps { sum += Int(rows[(start + i) * outWidth + x]) * down.weights[base + i] }
          out[y * outWidth + x] = clip8(sum)
        }
      }
    }
  }

  private static func rgb(_ pixels: [UInt8], channels: Int, count: Int) -> [UInt8] {
    if channels == 3 { return Array(pixels.prefix(count * 3)) }
    var out = [UInt8](repeating: 0, count: count * 3)
    for i in 0..<count {
      out[i * 3] = pixels[i * channels]
      out[i * 3 + 1] = pixels[i * channels + 1]
      out[i * 3 + 2] = pixels[i * channels + 2]
    }
    return out
  }

  private static func horizontal(
    _ pixels: [UInt8], channels: Int, width: Int, height: Int, outWidth: Int
  ) -> [UInt8] {
    let kernel = Kernel(inSize: width, outSize: outWidth)
    var out = [UInt8](repeating: 0, count: outWidth * height * 3)
    for y in 0..<height {
      let row = y * width
      for xx in 0..<outWidth {
        let start = kernel.bounds[xx * 2]
        let taps = kernel.bounds[xx * 2 + 1]
        let base = xx * kernel.size
        var r = half
        var g = half
        var b = half
        for x in 0..<taps {
          let p = (row + start + x) * channels
          let weight = kernel.weights[base + x]
          r += Int(pixels[p]) * weight
          g += Int(pixels[p + 1]) * weight
          b += Int(pixels[p + 2]) * weight
        }
        let o = (y * outWidth + xx) * 3
        out[o] = clip8(r)
        out[o + 1] = clip8(g)
        out[o + 2] = clip8(b)
      }
    }
    return out
  }

  private static func vertical(
    _ pixels: [UInt8], channels: Int, width: Int, height: Int, outHeight: Int
  ) -> [UInt8] {
    let kernel = Kernel(inSize: height, outSize: outHeight)
    var out = [UInt8](repeating: 0, count: width * outHeight * 3)
    for yy in 0..<outHeight {
      let start = kernel.bounds[yy * 2]
      let taps = kernel.bounds[yy * 2 + 1]
      let base = yy * kernel.size
      for x in 0..<width {
        var r = half
        var g = half
        var b = half
        for y in 0..<taps {
          let p = ((start + y) * width + x) * channels
          let weight = kernel.weights[base + y]
          r += Int(pixels[p]) * weight
          g += Int(pixels[p + 1]) * weight
          b += Int(pixels[p + 2]) * weight
        }
        let o = (yy * width + x) * 3
        out[o] = clip8(r)
        out[o + 1] = clip8(g)
        out[o + 2] = clip8(b)
      }
    }
    return out
  }

  private static func clip8(_ sum: Int) -> UInt8 {
    if sum >= clipMax { return 255 }
    if sum <= 0 { return 0 }
    return UInt8(sum >> precisionBits)
  }

  /// Resample.c `precompute_coeffs` + `normalize_coeffs_8bpc` for the bilinear filter.
  private struct Kernel {
    let size: Int
    var bounds: [Int]
    var weights: [Int]

    init(inSize: Int, outSize: Int) {
      let scale = Double(inSize) / Double(outSize)
      let filterScale = max(scale, 1)
      // The bilinear filter's support is 1.0, widened when shrinking.
      let support = filterScale
      size = Int(support.rounded(.up)) * 2 + 1
      bounds = [Int](repeating: 0, count: outSize * 2)
      weights = [Int](repeating: 0, count: outSize * size)
      for xx in 0..<outSize {
        let start = max(Int((Double(xx) + 0.5) * scale - support + 0.5), 0)
        let taps = min(Int((Double(xx) + 0.5) * scale + support + 0.5), inSize) - start
        bounds[xx * 2] = start
        bounds[xx * 2 + 1] = taps
        coefficients(scale: scale, at: xx, start: start, taps: taps) { i, weight in
          weights[xx * size + i] = weight
        }
      }
    }
  }

  private static func coefficients(
    scale: Double, at index: Int, start: Int, taps: Int, emit: (Int, Int) -> Void
  ) {
    let center = (Double(index) + 0.5) * scale
    let ss = 1 / max(1, scale)
    func triangle(_ x: Int) -> Double {
      let t = abs((Double(x + start) - center + 0.5) * ss)
      return t < 1 ? 1 - t : 0
    }
    var total = 0.0
    for x in 0..<taps { total += triangle(x) }
    for x in 0..<taps {
      let w = triangle(x)
      emit(x, Int(0.5 + (total != 0 ? w / total : w) * Double(one)))
    }
  }

  // Two tables of side records in a shared Metal buffer. An empty filter pads
  // with grey. A negative offset evaluates only the centre crop of a long axis.
  static let recordWidth = 48

  static func filters(
    input: Int, output: Int, offset: Int, side: Int, into table: UnsafeMutablePointer<Int32>
  ) throws {
    let scale = Double(input) / Double(output)
    let support = max(1, scale)
    for i in 0..<side {
      let record = table.advanced(by: i * recordWidth)
      let index = i - offset
      record[1] = 0
      if index < 0 || index >= output { continue }
      let center = (Double(index) + 0.5) * scale
      let start = max(Int(center - support + 0.5), 0)
      let taps = min(Int(center + support + 0.5), input) - start
      guard taps + 2 <= recordWidth else { throw APIError.invalid }
      record[0] = Int32(start)
      record[1] = Int32(taps)
      coefficients(scale: scale, at: index, start: start, taps: taps) { x, weight in
        record[x + 2] = Int32(weight)
      }
    }
  }
}
