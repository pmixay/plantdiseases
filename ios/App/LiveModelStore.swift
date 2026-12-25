import CoreML
import Foundation

struct LiveModels {
  let version: String
  let detector: any LeafDetecting
  let aqua: any LeafClassifying
  let iou: Float
  let trackTemperature: Double
  let views: Int
}

/// Only the public classifier stays warm between scans. The detector requires
/// a fresh authorized release check on each pass, even for an installed model.
actor LiveModelStore {
  static let shared = LiveModelStore()
  private let detector = ModelCache(directory: URL.applicationSupportDirectory
    .appendingPathComponent("coreml-detector", isDirectory: true))
  private let files = FileManager.default
  private let protection = Data.WritingOptions.completeFileProtectionUntilFirstUserAuthentication
  private var opening = false
  private var cached: (folder: URL, digest: String, runner: AquaCoreML)?
  private init() {}

  func forgetRemovedAqua() {
    if Aqua.cache.active != cached?.folder { cached = nil }
  }

  func open() async throws -> LiveModels? {
    guard !opening else { throw LiveSkip.busy }
    opening = true
    defer { opening = false }
    let live = try await API.send(API.request("live/manifest"))
    guard let release = try LiveRelease.parse(live) else {
      try detector.remove()
      return nil
    }
    guard Aqua.sha256(release.classes) == release.classesDigest,
      Aqua.sha256(release.digestInput) == release.bundleDigest else { throw APIError.invalid }
    let manifest = try await API.send(API.request("live/coreml/manifest"))
    guard let pack = try LivePack.parse(manifest, release: release) else {
      try detector.remove()
      return nil
    }
    guard let (_, installed) = Aqua.active, installed.bundle == pack.bundle,
      installed.version == release.version else { return nil }
    let aqua = try await classifier(bundle: pack.bundle)
    let program = try await detector.install(digest: pack.digest, build: { stage in
      try await self.compile(pack, manifest: manifest, at: stage)
    }, load: { folder in
      try self.verify(folder, pack: pack)
      let program = try LiveProgram(folder: folder, digest: pack.digest, threshold: release.thresholds.score)
      try await program.open()
      return program
    })
    return LiveModels(version: release.version,
                      detector: LeafDetectorCoreML(program: program, thresholds: release.thresholds),
                      aqua: aqua, iou: release.thresholds.iou, trackTemperature: release.trackTemperature,
                      views: release.views)
  }

  func sync() async throws -> AquaSync {
    let request = API.request("aqua/coreml/manifest")
    let (manifest, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.unavailable }
    guard let pack = try LivePack.parse(manifest) else {
      try Aqua.remove()
      return .withdrawn
    }
    let runner = try await Aqua.cache.install(digest: pack.digest, build: { stage in
      try await self.compile(pack, manifest: manifest, at: stage)
    }, load: { folder in
      let saved = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
      guard try LivePack.parse(saved)?.digest == pack.digest
      else { throw APIError.invalid }
      return try await self.loadAqua(folder, pack: pack)
    })
    if let folder = Aqua.cache.active { cached = (folder, pack.digest, runner) }
    return .ready(version: pack.version)
  }

  func classifier(bundle: String? = nil) async throws -> AquaCoreML {
    guard let (folder, pack) = Aqua.active, bundle == nil || pack.bundle == bundle else {
      throw APIError.unavailable
    }
    let runner = try await loadAqua(folder, pack: pack)
    if Aqua.cache.active == folder { cached = (folder, pack.digest, runner) }
    return runner
  }

  private func loadAqua(_ folder: URL, pack: LivePack) async throws -> AquaCoreML {
    try verify(folder, pack: pack)
    if let cached, cached.folder == folder, cached.digest == pack.digest { return cached.runner }
    let classes = try AquaJSON.parse(Data(contentsOf: folder.appendingPathComponent("aqua.json")))
    let profile = try AquaProfile(classes: classes, version: pack.version)
    guard profile.inputSize == 224 else { throw APIError.invalid }
    let program = try LiveProgram(folder: folder, digest: pack.digest, threshold: 0, classes: profile.classNames.count)
    try await program.open()
    return AquaCoreML(program: program, profile: profile)
  }

  // Stream to the session's temporary file, bound its size before mapping, and
  // refresh the bearer once. A guest has none: the server decides whether it needs one. Only
  // fixed same-origin requests are passed here.
  private func download(_ pack: LivePack) async throws -> Data {
    var request = API.request(pack.model.route + "pack")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    for fresh in [false, true] {
      if pack.model == .detector {
        let token = await API.token?(fresh)
        if fresh && token == nil { break }
        request.setValue(token.map { "Bearer " + $0 }, forHTTPHeaderField: "Authorization")
      }
      let (url, response) = try await URLSession.shared.download(for: request)
      defer { try? files.removeItem(at: url) }
      guard let http = response as? HTTPURLResponse else { throw APIError.invalid }
      if http.statusCode == 401 && !fresh && pack.model == .detector { continue }
      guard http.statusCode == 200 else { throw APIError(status: http.statusCode, body: Data()) }
      guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == pack.bytes else { throw APIError.invalid }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data.count == pack.bytes, Aqua.sha256(data) == pack.digest else { throw APIError.invalid }
      return data
    }
    throw APIError.signInRequired
  }

  private func compile(_ pack: LivePack, manifest: Data, at stage: URL) async throws {
    let blob = try await download(pack)
    try manifest.write(to: stage.appendingPathComponent("manifest.json"), options: protection)
    for member in pack.members {
      let data = blob.subdata(in: member.range)
      guard Aqua.sha256(data) == member.digest else { throw APIError.invalid }
      if member.path == "release.json", data != pack.header { throw APIError.invalid }
      if member.path.hasSuffix("Manifest.json") { try LivePack.checkPackage(data) }
      let url = stage.appendingPathComponent(member.path)
      try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: protection)
    }
    try Task.checkCancellation()
    let name = pack.model.rawValue
    let package = stage.appendingPathComponent(name + ".mlpackage", isDirectory: true)
    let compiled = try await MLModel.compileModel(at: package)
    defer { try? files.removeItem(at: compiled) }
    try files.moveItem(at: compiled, to: stage.appendingPathComponent(name + ".mlmodelc", isDirectory: true))
    try files.removeItem(at: package)
  }

  private func verify(_ folder: URL, pack: LivePack) throws {
    for member in pack.members.dropLast(3) {
      let data = try Data(contentsOf: folder.appendingPathComponent(member.path))
      guard data.count == member.range.count, Aqua.sha256(data) == member.digest,
        member.path != "release.json" || data == pack.header else { throw APIError.invalid }
    }
  }
}
