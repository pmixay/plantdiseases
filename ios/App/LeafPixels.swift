import Accelerate
import CoreImage
import CoreVideo
import ImageIO
import Metal

/// Both camera sources deliver landscape 420f. Read only the Y plane for tracking
/// and quality. JPEGs are made only when the pass retains a new or better photo.
final class LeafLuma {
  private var previous = [UInt8](repeating: 0, count: 96 * 72)
  private var current = [UInt8](repeating: 0, count: 96 * 72)
  private var scratch = [UInt8](repeating: 0, count: 320 * 320)
  private var last = -1000
  private var stableSince = 0
  private var anchor = LeafShift()
  private(set) var transform = LeafShift()
  private(set) var generation = 0
  private(set) var steady = false
  private(set) var exposure: Float = 0.5

  private static func scale(_ image: CVPixelBuffer, _ r: LiveRegion, into output: inout [UInt8],
                            width: Int, height: Int) -> Bool {
    guard CVPixelBufferGetPlaneCount(image) == 2,
      CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return false }
    let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
    var src = vImage_Buffer(data: base.advanced(by: r.y * stride + r.x), height: vImagePixelCount(r.height),
                            width: vImagePixelCount(r.width), rowBytes: stride)
    return output.withUnsafeMutableBytes { bytes in
      guard let data = bytes.baseAddress else { return false }
      var dst = vImage_Buffer(data: data, height: vImagePixelCount(height),
                              width: vImagePixelCount(width), rowBytes: width)
      return vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
    }
  }

  func track(_ image: CVPixelBuffer, now: Int) {
    let full = LiveRegion(x: 0, y: 0, width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
    let ok = Self.scale(image, full, into: &current, width: 96, height: 72)
    if ok { exposure = Float(current.reduce(0) { $0 + Int($1) }) / Float(current.count * 255) }
    let step = ok && now - last <= 120 ? LeafMotion.estimate(previous, current) : nil
    last = ok ? now : -1000
    swap(&previous, &current)
    if let step { transform = transform.then(step) }
    let drift = transform.since(anchor)
    if step == nil || !(0.25...4).contains(transform.scale) || abs(transform.dx) > 5 || abs(transform.dy) > 5 {
      generation += 1
      transform = LeafShift()
      anchor = transform
      stableSince = now
    } else if hypot(drift.dx, drift.dy) + abs(1 - drift.scale) > 0.012 {
      stableSince = now
      anchor = transform
    }
    steady = now - stableSince >= 250
  }

  func measure(_ image: CVPixelBuffer, crop: LiveRegion) throws -> LeafLook {
    let r = LiveRegion(x: crop.y, y: CVPixelBufferGetHeight(image) - crop.x - crop.width,
                       width: crop.height, height: crop.width)
    let side = min(r.width, r.height)
    let factor = min(1, (side < 160 ? 32.0 : 320.0) / Double(max(r.width, r.height)))
    let w = max(1, Int((Double(r.width) * factor).rounded())), h = max(1, Int((Double(r.height) * factor).rounded()))
    guard Self.scale(image, r, into: &scratch, width: w, height: h) else { throw APIError.invalid }
    var light = 0, sum = 0, squares = 0
    for i in 0..<(w*h) { light += Int(scratch[i]) }
    if side >= 160 {
      for y in 1..<(h-1) {
        for x in 1..<(w-1) {
          let i = y*w+x
          let v = Int(scratch[i-w]) + Int(scratch[i+w]) + Int(scratch[i-1])
            + Int(scratch[i+1]) - 4 * Int(scratch[i])
          sum += v
          squares += v * v
        }
      }
    }
    let n = Double(max(1, (w-2)*(h-2)))
    let variance = Double(squares) / n - pow(Double(sum) / n, 2)
    let quality = LeafQuality(side: side, variance: variance, exposure: Float(light) / Float(w*h*255))
    var look = LeafLook(quality: quality)
    if quality.problem == nil {
      look.hash = LeafAppearance.hash(scratch, width: w, height: h)
    }
    return look
  }
}

final class LeafEncoder {
  private let context = MTLCreateSystemDefaultDevice().map {
    CIContext(mtlDevice: $0, options: [.cacheIntermediates: false])
  }
  private let color = CGColorSpaceCreateDeviceRGB()

  func jpeg(_ frame: LiveFrame, region: LiveRegion) -> Data? {
    autoreleasepool {
      let image = CIImage(cvPixelBuffer: frame.buffer).oriented(.right)
      let rect = CGRect(x: region.x, y: Int(image.extent.height) - region.y - region.height,
                        width: region.width, height: region.height)
      let scale = min(1, 1024 / max(rect.width, rect.height))
      let w = floor(rect.width * scale), h = floor(rect.height * scale)
      guard min(w, h) >= 48 else { return nil }
      let upright = image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        .transformed(by: CGAffineTransform(scaleX: w / rect.width, y: h / rect.height))
        .cropped(to: CGRect(x: 0, y: 0, width: w, height: h)).settingProperties([:])
      let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
      for q in [0.9, 0.75] {
        if let data = context?.jpegRepresentation(of: upright, colorSpace: color, options: [key: q]),
          (1...1048576).contains(data.count) { return data }
      }
      return nil
    }
  }
}
