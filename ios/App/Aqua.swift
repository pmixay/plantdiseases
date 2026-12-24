import CryptoKit
import Foundation
import CoreVideo
import UIKit

enum Aqua {
  static let cache: ModelCache = {
    let files = FileManager.default
    let root = URL.applicationSupportDirectory
    // Previous installers used these two directories and a standalone 2.7.5 graph.
    for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? []
      where ["aqua", "live"].contains(name) || name.hasPrefix("aqua-2.7.5.") {
      try? files.removeItem(at: root.appendingPathComponent(name))
    }
    return ModelCache(directory: root.appendingPathComponent("coreml-aqua", isDirectory: true))
  }()

  static var active: (URL, LivePack)? {
    guard let folder = cache.active,
      let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
      let pack = try? LivePack.parse(data),
      let key = try? String(contentsOf: folder.appendingPathComponent("digest"), encoding: .utf8),
      key == pack.digest, FileManager.default.fileExists(atPath: folder.appendingPathComponent("aqua.mlmodelc").path)
    else { return nil }
    return (folder, pack)
  }

  static var installed: Bool { active != nil }
  static var version: String? { active?.1.version }
  static func remove() throws {
    try cache.remove()
    Task { await LiveModelStore.shared.forgetRemovedAqua() }
  }
  static func sync() async throws -> AquaSync { try await LiveModelStore.shared.sync() }

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  static func pixels(_ image: CGImage, width: Int, height: Int, rect: CGRect) throws -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    try buffer.withUnsafeMutableBytes { bytes in
      guard
        let ctx = CGContext(
          data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw APIError.invalid }
      ctx.interpolationQuality = .low
      ctx.draw(image, in: rect)
    }
    return buffer
  }

  static func blurry(_ image: CGImage) throws -> Bool {
    let scale = min(1, 320.0 / Double(max(image.width, image.height)))
    let w = Int(Double(image.width) * scale)
    let h = Int(Double(image.height) * scale)
    guard w > 2, h > 2 else { return true }
    let data = try pixels(image, width: w, height: h, rect: CGRect(x: 0, y: 0, width: w, height: h))
    var gray = [Int](repeating: 0, count: w * h)
    for i in gray.indices {
      let r = Int(data[4 * i])
      let g = Int(data[4 * i + 1])
      let b = Int(data[4 * i + 2])
      gray[i] = (r * 19595 + g * 38470 + b * 7471 + 32768) >> 16
    }
    var sum = 0.0
    var squares = 0.0
    for y in 1..<(h - 1) {
      for x in 1..<(w - 1) {
        let i = y * w + x
        let value = Double(gray[i - w] + gray[i + w] + gray[i - 1] + gray[i + 1] - 4 * gray[i])
        sum += value
        squares += value * value
      }
    }
    let count = Double((w - 2) * (h - 2))
    return squares / count - (sum / count) * (sum / count) < 50
  }

  static func predict(_ data: Data) async throws -> Diagnosis {
    guard installed else { throw APIError.unavailable }
    guard let image = UIImage(data: data)?.cgImage else { throw APIError.invalid }
    if try blurry(image) { return AquaVerdict.blurry }
    let runner = try await LiveModelStore.shared.classifier()
    let buffer = try photo(image)
    let region = LiveRegion(x: 0, y: 0, width: image.width, height: image.height)
    return try await runner.classify(LiveFrame(buffer: buffer, rotation: .upright), region: region).value
  }

  /// Decode the upright ScanFlow JPEG at native resolution. Only Metal resizes it.
  private static func photo(_ image: CGImage) throws -> CVPixelBuffer {
    let attributes: [String: Any] = [
      kCVPixelBufferMetalCompatibilityKey as String: true,
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    var output: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                              attributes as CFDictionary, &output) == kCVReturnSuccess, let output,
      CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { throw APIError.invalid }
    defer { CVPixelBufferUnlockBaseAddress(output, []) }
    guard let base = CVPixelBufferGetBaseAddress(output),
      let context = CGContext(data: base, width: image.width, height: image.height, bitsPerComponent: 8,
                              bytesPerRow: CVPixelBufferGetBytesPerRow(output), space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { throw APIError.invalid }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return output
  }
}
