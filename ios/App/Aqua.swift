import CryptoKit
import Foundation
import TensorFlowLite
import UIKit

/// The on-device Aqua model. How to feed it (class order, input size, resize, normalization,
/// the OOD floor) comes from the server's sidecar through `AquaRelease`, with Android's rules,
/// so a new release installs without an app update. Each install lives in a folder named by
/// its bundle digest and a pointer file selects it: a failed update leaves the last model.
enum Aqua {
  private static let root = URL.applicationSupportDirectory.appendingPathComponent(
    "aqua", isDirectory: true)
  private static let pointer = root.appendingPathComponent("active")
  /// What builds before the sidecar stored: the 2.7.5 graph alone. The next install removes it.
  private static let legacy = URL.applicationSupportDirectory.appendingPathComponent(
    "aqua-2.7.5.tflite")
  private static let modelName = "model.tflite"
  private static let manifestName = "manifest.json"
  private static let protection = Data.WritingOptions.completeFileProtectionUntilFirstUserAuthentication

  /// The active install's folder, when both of its files are there.
  private static var active: URL? {
    guard let text = try? String(contentsOf: pointer, encoding: .utf8),
      let bundle = AquaRelease.digest(text.trimmingCharacters(in: .whitespacesAndNewlines))
    else { return nil }
    let folder = root.appendingPathComponent(bundle, isDirectory: true)
    let files = [modelName, manifestName].map { folder.appendingPathComponent($0).path }
    return files.allSatisfy { FileManager.default.fileExists(atPath: $0) } ? folder : nil
  }

  static var installed: Bool { active != nil }

  /// The installed model's version, for Profile.
  static var version: String? {
    guard let folder = active,
      let data = try? Data(contentsOf: folder.appendingPathComponent(manifestName))
    else { return nil }
    return (try? AquaRelease.parse(data))?.version
  }

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// The manifest's own digests: the sidecar, and the pair of model and sidecar.
  private static func verify(_ release: AquaRelease) throws {
    guard sha256(release.canonicalClasses) == release.classesSha,
      sha256(release.bundleDigestInput) == release.bundleSha
    else { throw APIError.invalid }
  }

  /// Reads the server's manifest and installs its model unless the phone already has it. A
  /// manifest without a model withdraws the installed one, as on Android; a failed request
  /// changes nothing.
  static func sync() async throws -> AquaSync {
    let (manifest, response) = try await URLSession.shared.data(
      for: API.request("aqua/manifest"))
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.unavailable }
    guard let release = try AquaRelease.parse(manifest) else {
      try remove()
      return .withdrawn
    }
    try verify(release)
    if active?.lastPathComponent == release.bundleSha { return .ready(version: release.version) }
    let (model, modelResponse) = try await URLSession.shared.data(for: API.request("aqua/model"))
    guard (modelResponse as? HTTPURLResponse)?.statusCode == 200 else {
      throw APIError.unavailable
    }
    guard model.count <= AquaRelease.maxModelBytes,
      release.sizeBytes.map({ $0 == model.count }) ?? true, sha256(model) == release.modelSha
    else { throw APIError.invalid }
    // A digest-valid file can still be another export: check its tensors before it goes live.
    _ = try interpreter(model, release.profile)
    try activate(model: model, manifest: manifest, bundle: release.bundleSha)
    return .ready(version: release.version)
  }

  private static func activate(model: Data, manifest: Data, bundle: String) throws {
    let files = FileManager.default
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let staging = root.appendingPathComponent(
      ".\(bundle)-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: staging) }
    try model.write(to: staging.appendingPathComponent(modelName), options: [.atomic, protection])
    try manifest.write(
      to: staging.appendingPathComponent(manifestName), options: [.atomic, protection])
    let folder = root.appendingPathComponent(bundle, isDirectory: true)
    if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
    try files.moveItem(at: staging, to: folder)
    try Data(bundle.utf8).write(to: pointer, options: [.atomic, protection])
    // Only the active install stays.
    let items = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    for item in items where ![bundle, pointer.lastPathComponent].contains(item.lastPathComponent) {
      try? files.removeItem(at: item)
    }
    try? files.removeItem(at: legacy)
  }

  /// Removes every installed model: Profile's Remove, or a model the server withdrew.
  static func remove() throws {
    let files = FileManager.default
    for item in [root, legacy] where files.fileExists(atPath: item.path) {
      try files.removeItem(at: item)
    }
  }

  /// The graph must take the sidecar's input and give one float logit per class (Android's
  /// `validateStagedTensorContract`).
  private static func interpreter(_ model: Data, _ profile: AquaProfile) throws -> Interpreter {
    do {
      let runner = try Interpreter(modelData: model)
      try runner.allocateTensors()
      guard runner.inputTensorCount == 1, runner.outputTensorCount == 1 else {
        throw APIError.invalid
      }
      let input = try runner.input(at: 0)
      let output = try runner.output(at: 0)
      guard input.dataType == .float32, output.dataType == .float32,
        input.shape.dimensions == [1, profile.inputSize, profile.inputSize, 3],
        output.shape.dimensions == [1, profile.classNames.count]
      else { throw APIError.invalid }
      return runner
    } catch {
      throw APIError.invalid
    }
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
    guard let folder = active else { throw APIError.unavailable }
    guard let image = UIImage(data: data)?.cgImage else { throw APIError.invalid }
    if try blurry(image) { return AquaVerdict.blurry }
    let manifest = try Data(contentsOf: folder.appendingPathComponent(manifestName))
    guard let release = try AquaRelease.parse(manifest),
      release.bundleSha == folder.lastPathComponent
    else { throw APIError.invalid }
    try verify(release)
    let modelBytes = try Data(contentsOf: folder.appendingPathComponent(modelName))
    // The interpreter reads the bytes that were just checked, never the file again.
    guard sha256(modelBytes) == release.modelSha else { throw APIError.invalid }
    let profile = release.profile
    // The photo at its own size; the model view is made by Pillow's resize, as in training.
    let rgba = try pixels(
      image, width: image.width, height: image.height,
      rect: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let input = profile.input(rgba, channels: 4, width: image.width, height: image.height)
    var logits = [Float](repeating: 0, count: profile.classNames.count)
    do {
      let runner = try interpreter(modelBytes, profile)
      _ = try runner.copy(input.withUnsafeBufferPointer { Data(buffer: $0) }, toInputAt: 0)
      try runner.invoke()
      let output = try runner.output(at: 0).data
      guard output.count == logits.count * MemoryLayout<Float>.size else {
        throw APIError.invalid
      }
      _ = logits.withUnsafeMutableBytes { output.copyBytes(to: $0) }
    } catch {
      throw APIError.invalid
    }
    return try AquaVerdict.diagnosis(logits: logits, profile: profile).validated()
  }
}

extension Aqua {
  /// Use the same verified installation as ordinary photos. The live CPU runner locks
  /// LiteRT tensors directly because Interpreter.copy and output(at:) materialise Data.
  static func liveClassifier() throws -> any LeafClassifying {
    guard let folder = active else { throw APIError.unavailable }
    let manifest = try Data(contentsOf: folder.appendingPathComponent(manifestName))
    guard let release = try AquaRelease.parse(manifest), release.bundleSha == folder.lastPathComponent
    else { throw APIError.invalid }
    try verify(release)
    let bytes = try Data(contentsOf: folder.appendingPathComponent(modelName), options: .mappedIfSafe)
    guard sha256(bytes) == release.modelSha else { throw APIError.invalid }
    return try LiveAquaCPU(bytes: bytes, profile: release.profile)
  }
}
