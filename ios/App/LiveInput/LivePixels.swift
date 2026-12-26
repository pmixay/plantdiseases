import CoreVideo
import Foundation
import Metal
#if SWIFT_PACKAGE
  @testable import PlantCore
#endif

/// The caller retains the original frame through detection and any Aqua crops.
struct LiveFrame {
  let buffer: CVPixelBuffer
  let rotation: LiveRotation
  var prepared: CVPixelBuffer?

  func geometry(region: LiveRegion?, aqua: AquaProfile? = nil) throws -> LiveGeometry {
    let swap = rotation == .clockwise || rotation == .counterclockwise
    let w = CVPixelBufferGetWidth(buffer)
    let h = CVPixelBufferGetHeight(buffer)
    return try LiveGeometry(width: swap ? h : w, height: swap ? w : h, region: region,
                            side: aqua?.inputSize ?? 640, aqua: aqua)
  }
}

/// One in-flight request per runner. No staging image or CPU frame lock on the Core ML path.
final class LivePixels {
  let image: CVPixelBuffer
  private let pool: CVPixelBufferPool
  private let cache: CVMetalTextureCache
  private let target: CVMetalTexture
  private let queue: MTLCommandQueue
  private let first, second: MTLComputePipelineState
  private let scratch, filters: MTLBuffer
  private let side: Int
  private var previous: LiveGeometry?

  init(side: Int) throws {
    self.side = side
    var pool: CVPixelBufferPool?
    var buffer: CVPixelBuffer?
    var cache: CVMetalTextureCache?
    let attributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
      kCVPixelBufferMetalCompatibilityKey as String: true,
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
      let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
      let buffer, CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
      let cache, let scratch = device.makeBuffer(length: side * 4096 * 4, options: .storageModePrivate),
      let filters = device.makeBuffer(length: side * PilResize.recordWidth * 8, options: .storageModeShared)
    else { throw APIError.unavailable }
    let library = try device.makeLibrary(source: LiveResize.source, options: nil)
    guard let a = library.makeFunction(name: "liveFirst"), let b = library.makeFunction(name: "liveSecond")
    else { throw APIError.unavailable }
    first = try device.makeComputePipelineState(function: a)
    second = try device.makeComputePipelineState(function: b)
    self.pool = pool
    self.cache = cache
    self.queue = queue
    self.scratch = scratch
    self.filters = filters
    image = buffer
    target = try Self.view(cache, buffer, .bgra8Unorm, side, side, 0, writing: true)
  }

  private static let readUsage = [kCVMetalTextureUsage as String: MTLTextureUsage.shaderRead.rawValue] as CFDictionary
  private static let writeUsage = [kCVMetalTextureUsage as String: MTLTextureUsage.shaderWrite.rawValue] as CFDictionary

  private static func view(
    _ cache: CVMetalTextureCache, _ image: CVPixelBuffer, _ format: MTLPixelFormat,
    _ width: Int, _ height: Int, _ plane: Int, writing: Bool = false
  ) throws -> CVMetalTexture {
    var view: CVMetalTexture?
    let attributes = writing ? writeUsage : readUsage
    guard CVMetalTextureCacheCreateTextureFromImage(
      nil, cache, image, attributes, format, width, height, plane, &view) == kCVReturnSuccess,
      let view, CVMetalTextureGetTexture(view) != nil
    else { throw APIError.invalid }
    return view
  }

  func render(_ frame: LiveFrame, _ geometry: LiveGeometry) async throws {
    let source = frame.buffer
    let w = CVPixelBufferGetWidth(source)
    let h = CVPixelBufferGetHeight(source)
    let swap = frame.rotation == .clockwise || frame.rotation == .counterclockwise
    guard geometry.side == side, geometry.width == (swap ? h : w), geometry.height == (swap ? w : h),
      CVPixelBufferGetIOSurface(source) != nil else { throw APIError.invalid }
    let y, uv: CVMetalTexture
    let mode: UInt32
    switch CVPixelBufferGetPixelFormatType(source) {
    case kCVPixelFormatType_32BGRA:
      y = try Self.view(cache, source, .bgra8Unorm, w, h, 0)
      uv = y  // Both slots must be bound, only texture zero is read.
      mode = 2
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
      guard let matrix = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, nil)
      else { throw APIError.invalid }
      let hd = CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
      guard hd || CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4) else { throw APIError.invalid }
      mode = hd ? 1 : 0
      y = try Self.view(cache, source, .r8Unorm, w, h, 0)
      uv = try Self.view(cache, source, .rg8Unorm, w / 2, h / 2, 1)
    default: throw APIError.invalid
    }
    defer { withExtendedLifetime((y, uv)) {} }
    let r = geometry.region
    let vertical = geometry.verticalFirst
    let length = side * PilResize.recordWidth
    if previous != geometry {
      let base = filters.contents().assumingMemoryBound(to: Int32.self)
      try PilResize.filters(input: r.width, output: geometry.scaledWidth, offset: geometry.left,
                            side: side, into: base)
      try PilResize.filters(input: r.height, output: geometry.scaledHeight, offset: geometry.top,
                            side: side, into: base.advanced(by: length))
      previous = geometry
    }
    var parameters = SIMD8<UInt32>(
      UInt32(r.x), UInt32(r.y), UInt32(r.width), UInt32(r.height),
      UInt32(frame.rotation.rawValue), mode, vertical ? 1 : 0, UInt32(PilResize.recordWidth))
    guard let command = queue.makeCommandBuffer() else { throw APIError.unavailable }
    for pass in 0...1 {
      guard let encoder = command.makeComputeCommandEncoder() else { throw APIError.unavailable }
      encoder.setComputePipelineState(pass == 0 ? first : second)
      encoder.setBuffer(filters, offset: (pass == 0) == vertical ? length * 4 : 0, index: 0)
      encoder.setBuffer(scratch, offset: 0, index: 1)
      encoder.setBytes(&parameters, length: MemoryLayout<SIMD8<UInt32>>.stride, index: 2)
      if pass == 0 {
        encoder.setTexture(CVMetalTextureGetTexture(y), index: 0)
        encoder.setTexture(CVMetalTextureGetTexture(uv), index: 1)
      } else {
        encoder.setTexture(CVMetalTextureGetTexture(target), index: 0)
      }
      let rows = pass == 0 ? (vertical ? r.width : r.height) : side
      encoder.dispatchThreads(MTLSize(width: side, height: rows, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
      encoder.endEncoding()
    }
    let completed = await withCheckedContinuation { continuation in
      command.addCompletedHandler { buffer in continuation.resume(returning: buffer.status == .completed) }
      command.commit()
    }
    guard completed else { throw APIError.unavailable }
  }

  func probe() throws {
    guard CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess else { throw APIError.invalid }
    defer { CVPixelBufferUnlockBaseAddress(image, []) }
    guard let base = CVPixelBufferGetBaseAddress(image) else { throw APIError.invalid }
    for y in 0..<side {
      let line = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
      for x in 0..<side {
        line[x * 4] = UInt8(truncatingIfNeeded: x * y + 7)
        line[x * 4 + 1] = UInt8(truncatingIfNeeded: x * x + 5 * y)
        line[x * 4 + 2] = UInt8(truncatingIfNeeded: 17 * x + 3 * y)
        line[x * 4 + 3] = 255
      }
    }
  }
}
