import CoreML
import Foundation

struct LiveModels {
  let version: String
  let detector: any LeafDetecting
  let aqua: any LeafClassifying
  let iou: Float
}

/// Call once per authorized pass and discard the returned actors when that pass
/// ends. No public "open cached model" path bypasses the fresh role check.
actor LiveModelStore {
  static let shared = LiveModelStore()
  private let root = URL.applicationSupportDirectory.appendingPathComponent("live", isDirectory: true)
  private let files = FileManager.default
  private let protection = Data.WritingOptions.completeFileProtectionUntilFirstUserAuthentication
  private var busy = false
  private init() {}

  func open() async throws -> LiveModels? {
    // A replacement session may arrive while a cancelled model load unwinds.
    while busy { try await Task.sleep(for: .milliseconds(50)) }
    try Task.checkCancellation()
    busy = true
    defer { busy = false }
    let live = try await API.send(API.request("live/manifest"))
    guard let release = try LiveRelease.parse(live) else {
      try remove(root)
      return nil
    }
    guard Aqua.sha256(release.classes) == release.classesDigest,
      Aqua.sha256(release.digestInput) == release.bundleDigest else { throw APIError.invalid }
    let core = root.appendingPathComponent("coreml", isDirectory: true)
    let fallback = root.appendingPathComponent("lite", isDirectory: true)
    let manifest: Data?
    do {
      manifest = try await API.send(API.request("live/coreml/manifest"))
    } catch APIError.server(404, _) {
      manifest = nil  // Before the iPhone endpoints are deployed.
    }
    if let manifest {
      if let pack = try LivePack.parse(manifest, release: release) {
        try prepare(core)
        let models = try await install(pack, in: core, release: release)
        try? remove(fallback)
        return models
      }
      try remove(core)
    }
    try prepare(fallback)
    let file = fallback.appendingPathComponent("detector.tflite")
    let data: Data
    let downloaded: Bool
    if let cached = try? Data(contentsOf: file, options: .mappedIfSafe),
      cached.count == release.bytes, Aqua.sha256(cached) == release.graph {
      data = cached
      downloaded = false
    } else {
      downloaded = true
      data = try await download(API.request("live/model", query: ["size": "640"]),
                                size: release.bytes, hash: release.graph)
    }
    let runner = try LeafDetectorLiteRT(data: data, release: release)
    try Task.checkCancellation()
    if downloaded { try data.write(to: file, options: [.atomic, protection]) }
    return LiveModels(version: release.version, detector: runner, aqua: try Aqua.liveClassifier(),
                      iou: release.thresholds.iou)
  }

  private func prepare(_ location: URL) throws {
    var directory = location
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
  }

  private func remove(_ path: URL) throws {
    if files.fileExists(atPath: path.path) { try files.removeItem(at: path) }
  }

  // Stream to the session's temporary file, bound its size before mapping, and
  // refresh the bearer once. Only fixed same-origin requests are passed here.
  private func download(_ request: URLRequest, size: Int, hash: String) async throws -> Data {
    var request = request
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    for fresh in [false, true] {
      guard let token = await API.token?(fresh) else { throw APIError.signInRequired }
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      let (url, response) = try await URLSession.shared.download(for: request)
      defer { try? files.removeItem(at: url) }
      guard let http = response as? HTTPURLResponse else { throw APIError.invalid }
      if http.statusCode == 401 && !fresh { continue }
      guard http.statusCode == 200 else { throw APIError(status: http.statusCode, body: Data()) }
      guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else { throw APIError.invalid }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data.count == size, Aqua.sha256(data) == hash else { throw APIError.invalid }
      return data
    }
    throw APIError.signInRequired
  }

  private func install(_ pack: LivePack, in directory: URL, release: LiveRelease) async throws -> LiveModels {
    let pointer = directory.appendingPathComponent("active")
    if let id = try? String(contentsOf: pointer, encoding: .utf8), UUID(uuidString: id) != nil {
      let active = directory.appendingPathComponent(id, isDirectory: true)
      if let digest = try? String(contentsOf: active.appendingPathComponent("digest"), encoding: .utf8),
        digest == pack.digest, let existing = try? await load(active, pack: pack, release: release) {
        return existing
      }
    }
    try Task.checkCancellation()
    let blob = try await download(API.request("live/coreml/pack"), size: pack.bytes, hash: pack.digest)
    let id = UUID().uuidString
    let stage = directory.appendingPathComponent(id, isDirectory: true)
    try prepare(stage)
    var activated = false
    defer { if !activated { try? remove(stage) } }
    for member in pack.members {
      let data = blob.subdata(in: member.range)
      guard Aqua.sha256(data) == member.digest else { throw APIError.invalid }
      if member.path == "release.json", data != pack.header { throw APIError.invalid }
      if member.path.hasSuffix("Manifest.json") { try LivePack.checkPackage(data) }
      let url = stage.appendingPathComponent(member.path)
      try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: protection)
    }
    for name in ["detector", "aqua"] {
      try Task.checkCancellation()
      let package = stage.appendingPathComponent(name + ".mlpackage", isDirectory: true)
      let compiled = try await MLModel.compileModel(at: package)
      defer { try? files.removeItem(at: compiled) }
      try files.moveItem(at: compiled, to: stage.appendingPathComponent(name + ".mlmodelc", isDirectory: true))
      try remove(package)
    }
    let models = try await load(stage, pack: pack, release: release)
    try Task.checkCancellation()
    try Data(pack.digest.utf8).write(to: stage.appendingPathComponent("digest"), options: protection)
    try Data(id.utf8).write(to: pointer, options: [.atomic, protection])
    activated = true
    for item in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
      where item.lastPathComponent != id && item.lastPathComponent != "active" {
      try? remove(item)
    }
    return models
  }

  private func load(_ folder: URL, pack: LivePack, release: LiveRelease) async throws -> LiveModels {
    for member in pack.members.prefix(4) {
      let data = try Data(contentsOf: folder.appendingPathComponent(member.path))
      guard data.count == member.range.count, Aqua.sha256(data) == member.digest else { throw APIError.invalid }
    }
    let classes = try AquaJSON.parse(Data(contentsOf: folder.appendingPathComponent("aqua.json")))
    let profile = try AquaProfile(classes: classes, version: release.version)
    guard profile.inputSize == 224 else { throw APIError.invalid }
    let detector = try LiveProgram(folder: folder, digest: pack.digest, threshold: release.thresholds.score)
    try await detector.open()
    let aqua = try LiveProgram(folder: folder, digest: pack.digest, threshold: 0, classes: profile.classNames.count)
    try await aqua.open()
    return LiveModels(version: release.version,
                      detector: LeafDetectorCoreML(program: detector, thresholds: release.thresholds),
                      aqua: AquaCoreML(program: aqua, profile: profile), iou: release.thresholds.iou)
  }
}
