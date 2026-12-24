import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// One release of the live leaf detector as `/api/live/manifest` describes it (Android's
/// `LiveManifest`): two graphs of the same training, 320 and 640 pixels, each with the sidecar
/// that says how to feed it. The rules are Android's, so a new release needs no app update.
struct LiveModelRelease: Equatable {
  static let sizes = [320, 640]

  struct Graph: Equatable {
    let size: Int
    let modelSha: String
    let classesSha: String
    let bundleSha: String
    let sizeBytes: Int
    let classes: AquaJSON
  }

  let version: String
  /// How much to soften the fused phone verdict of a leaf: a server setting, not a part of the
  /// bundle. 1 changes nothing.
  let trackTemperature: Float
  let graphs: [Graph]

  /// Nil when the server answers `available: false`. A manifest of another bundle schema throws
  /// `unavailable`, a malformed one `invalid`: both graphs have to be complete and bound to
  /// each other before one of them is worth a download.
  static func parse(_ data: Data) throws -> LiveModelRelease? {
    let json = try AquaJSON.parse(data)
    guard let available = json["available"]?.bool else { throw APIError.invalid }
    if !available { return nil }
    guard json["bundle_schema_version"]?.number == 1 else { throw APIError.unavailable }
    guard let version = json["version"]?.string,
      !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      case .object(let models)? = json["models"], Set(models.keys) == Set(sizes.map(String.init))
    else { throw APIError.invalid }
    let graphs = try sizes.map { try graph($0, version: version, models: models) }
    return LiveModelRelease(
      version: version, trackTemperature: temperature(json["tuning"]), graphs: graphs)
  }

  func graph(_ size: Int) -> Graph? { graphs.first { $0.size == size } }

  private static func temperature(_ tuning: AquaJSON?) -> Float {
    guard let value = tuning?["track_temperature"]?.number, (0.5...5).contains(value) else {
      return 1
    }
    return Float(value)
  }

  private static func graph(_ size: Int, version: String, models: [String: AquaJSON]) throws
    -> Graph
  {
    let model = models[String(size)]
    guard let modelSha = lowercaseDigest(model?["sha256"]),
      let classesSha = lowercaseDigest(model?["classes_sha256"]),
      let bundleSha = lowercaseDigest(model?["bundle_sha256"]),
      let bytes = model?["size_bytes"]?.number, bytes == bytes.rounded(), bytes >= 1,
      bytes <= Double(AquaRelease.maxModelBytes),
      model?["filename"]?.string == fileName(size), let classes = model?["classes"],
      case .object(let digests)? = classes["graph_sha256"], digests.keys.count == models.count,
      models.allSatisfy({ key, other in
        digests[key]?.string?.lowercased() == other["sha256"]?.string
      })
    else { throw APIError.invalid }
    _ = try LiveDetectorProfile(classes: classes, size: size, version: version, modelSha: modelSha)
    return Graph(
      size: size, modelSha: modelSha, classesSha: classesSha, bundleSha: bundleSha,
      sizeBytes: Int(bytes), classes: classes)
  }

  static func fileName(_ size: Int) -> String { "detector_\(size).tflite" }

  /// The manifest writes its digests in lower case. Another spelling is another file's.
  private static func lowercaseDigest(_ value: AquaJSON?) -> String? {
    guard let text = value?.string, AquaRelease.digest(text) == text else { return nil }
    return text
  }

  /// The bytes the server hashes into `bundle_sha256` (`server/bundle.py`): a tag, then the
  /// model and the classes digests as raw bytes. The tag is part of the digest.
  static func bundleDigestInput(modelSha: String, classesSha: String) -> Data {
    var data = Data("plantvision-live-detector-v1\u{0}".utf8)
    data.append(contentsOf: AquaRelease.bytes(modelSha))
    data.append(contentsOf: AquaRelease.bytes(classesSha))
    return data
  }
}

/// How to feed one detector graph and read its boxes, from its sidecar (Android's
/// `LiveModelManager.validSidecar` and `LeafDetector.parseConfig`).
struct LiveDetectorProfile: Equatable {
  let inputSize: Int
  let mean: [Float]
  let std: [Float]
  let scoreThreshold: Float
  let nmsThreshold: Float
  let maxDetections: Int
  /// The digest of the other graph of the same release.
  let partnerSha: String

  init(classes: AquaJSON, size: Int, version: String, modelSha: String) throws {
    guard let names = classes["class_names"]?.array?.map({ $0.string ?? "" }), !names.isEmpty,
      Set(names).count == names.count,
      names.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
      classes["model_family"]?.string == "live_detector",
      classes["model_version"]?.string == version,
      case .object(let digests)? = classes["graph_sha256"],
      Set(digests.keys) == Set(LiveModelRelease.sizes.map(String.init)),
      digests[String(size)]?.string?.lowercased() == modelSha,
      let partner = digests.first(where: { $0.key != String(size) })?.value.string,
      classes["training"]?["img_size"]?.number == Double(size),
      let inference = classes["inference"], inference["layout"]?.string == "NHWC",
      inference["output_semantics"]?.string == "boxes_cxcywh_score_pixels",
      let mean = Self.triple(inference["normalize_mean"]),
      let std = Self.triple(inference["normalize_std"]), std.allSatisfy({ $0 > 0 }),
      let score = Self.limited(classes["detector"]?["score_threshold"], 0.35, 0...1),
      let nms = Self.limited(classes["detector"]?["nms_iou_threshold"], 0.5, 0...1),
      let count = Self.limited(classes["detector"]?["max_detections"], 32, 1...256)
    else { throw APIError.invalid }
    inputSize = size
    self.mean = mean
    self.std = std
    scoreThreshold = Float(score)
    nmsThreshold = Float(nms)
    maxDetections = Int(count)
    partnerSha = partner.lowercased()
  }

  private static func triple(_ value: AquaJSON?) -> [Float]? {
    guard let values = value?.array, values.count == 3 else { return nil }
    let numbers = values.compactMap(\.number).map { Float($0) }
    return numbers.count == 3 && numbers.allSatisfy(\.isFinite) ? numbers : nil
  }

  private static func limited(_ value: AquaJSON?, _ missing: Double, _ range: ClosedRange<Double>)
    -> Double?
  {
    guard let value, value != .null else { return missing }
    return value.number.flatMap { range.contains($0) ? $0 : nil }
  }
}

/// The detector graphs on this phone (Android's `LiveModelManager`). A graph and its sidecar
/// share one folder, and a pointer file selects it, so a partial download never reaches a pass.
/// SHA-256 comes from the app: this package has no crypto on Linux.
struct LiveModelStore {
  /// The pointer to the active folder of one size, with everything its files must match.
  struct Installed: Codable, Equatable {
    let size: Int
    let version: String
    let modelSha: String
    let classesSha: String
    let bundleSha: String
    let folder: String
  }

  let root: URL
  let sha256: (Data) -> String
  /// The app adds file protection here.
  var writing: Data.WritingOptions = .atomic

  private var files: FileManager { .default }

  func modelURL(_ installed: Installed) -> URL {
    root.appendingPathComponent(installed.folder, isDirectory: true)
      .appendingPathComponent(LiveModelRelease.fileName(installed.size))
  }

  private func classesURL(_ installed: Installed) -> URL {
    root.appendingPathComponent(installed.folder, isDirectory: true)
      .appendingPathComponent("classes.json")
  }

  private func pointerURL(_ size: Int) -> URL {
    root.appendingPathComponent("active_\(size).json")
  }

  /// The active graph when its files still match their digests. It reads the whole file, so ask
  /// once per pass and off the main thread. No network: a pass starts from what is installed.
  func installed(_ size: Int) -> (graph: Installed, profile: LiveDetectorProfile)? {
    guard let pointer = try? Data(contentsOf: pointerURL(size)),
      let active = try? JSONDecoder().decode(Installed.self, from: pointer), active.size == size,
      Self.isFolder(active.folder), active.folder.hasPrefix(active.bundleSha + "-"),
      let sidecar = try? Data(contentsOf: classesURL(active)),
      let classes = try? AquaJSON.parse(sidecar),
      sha256(Data(classes.canonical.utf8)) == active.classesSha,
      bundleSha(active.modelSha, active.classesSha) == active.bundleSha,
      let profile = try? LiveDetectorProfile(
        classes: classes, size: size, version: active.version, modelSha: active.modelSha),
      let model = try? Data(contentsOf: modelURL(active), options: .mappedIfSafe),
      sha256(model) == active.modelSha
    else { return nil }
    return (active, profile)
  }

  /// Whether the phone already has exactly what the manifest offers.
  func has(_ graph: LiveModelRelease.Graph, version: String) -> Bool {
    guard let active = installed(graph.size)?.graph else { return false }
    return active.version == version && active.modelSha == graph.modelSha
      && active.classesSha == graph.classesSha && active.bundleSha == graph.bundleSha
  }

  /// Puts a downloaded graph in place after checking its bytes, its sidecar and the digest that
  /// binds both. A failure leaves the active graph as it was.
  func install(_ graph: LiveModelRelease.Graph, version: String, model: Data) throws {
    guard model.count == graph.sizeBytes, sha256(model) == graph.modelSha,
      sha256(Data(graph.classes.canonical.utf8)) == graph.classesSha,
      bundleSha(graph.modelSha, graph.classesSha) == graph.bundleSha
    else { throw APIError.invalid }
    _ = try LiveDetectorProfile(
      classes: graph.classes, size: graph.size, version: version, modelSha: graph.modelSha)
    let next = Installed(
      size: graph.size, version: version, modelSha: graph.modelSha, classesSha: graph.classesSha,
      bundleSha: graph.bundleSha, folder: "\(graph.bundleSha)-\(UUID().uuidString.lowercased())")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let staging = root.appendingPathComponent(".\(next.folder).tmp", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: staging) }
    try model.write(
      to: staging.appendingPathComponent(LiveModelRelease.fileName(graph.size)), options: writing)
    try Data(graph.classes.canonical.utf8).write(
      to: staging.appendingPathComponent("classes.json"), options: writing)
    let folder = root.appendingPathComponent(next.folder, isDirectory: true)
    try files.moveItem(at: staging, to: folder)
    do {
      try JSONEncoder().encode(next).write(to: pointerURL(graph.size), options: writing)
    } catch {
      try? files.removeItem(at: folder)
      throw error
    }
    prune(size: graph.size, active: next.folder)
  }

  /// Keeps one previous generation of each size for a pass that already read the older pointer,
  /// and removes the staging folders of a killed app.
  func prune(size: Int, active: String) {
    let names = (try? files.contentsOfDirectory(atPath: root.path)) ?? []
    for name in names where name.hasPrefix(".") && name.hasSuffix(".tmp") {
      try? files.removeItem(at: root.appendingPathComponent(name))
    }
    let older = names.filter { $0 != active && Self.isFolder($0) }
      .map { root.appendingPathComponent($0, isDirectory: true) }
      .filter {
        files.fileExists(
          atPath: $0.appendingPathComponent(LiveModelRelease.fileName(size)).path)
      }
      .sorted { modified($0) > modified($1) }
    for folder in older.dropFirst() { try? files.removeItem(at: folder) }
  }

  private func modified(_ url: URL) -> Date {
    (try? files.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
  }

  /// The manifest's track temperature, kept for passes that start before the manifest is checked.
  var trackTemperature: Float {
    guard let data = try? Data(contentsOf: temperatureURL),
      let value = try? JSONDecoder().decode([Float].self, from: data).first,
      (0.5...5).contains(value)
    else { return 1 }
    return value
  }

  func save(trackTemperature: Float) throws {
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    try JSONEncoder().encode([trackTemperature]).write(to: temperatureURL, options: writing)
  }

  private var temperatureURL: URL { root.appendingPathComponent("track_temperature.json") }

  private func bundleSha(_ modelSha: String, _ classesSha: String) -> String {
    sha256(LiveModelRelease.bundleDigestInput(modelSha: modelSha, classesSha: classesSha))
  }

  /// `<bundle digest>-<UUID>`, so nothing in the pointer can lead outside the root.
  private static func isFolder(_ name: String) -> Bool {
    let digest = String(name.prefix(64))
    return AquaRelease.digest(digest) == digest && name.dropFirst(64).first == "-"
      && UUID(uuidString: String(name.dropFirst(65))) != nil
  }
}

/// Reads the manifest and installs what it offers (Android's `LiveModelRepository.sync`).
/// `manifest` and `model` are the two requests, so the order and the checks run without a network.
enum LiveModelSync {
  /// `GET /api/live/manifest`.
  static var manifestRequest: URLRequest { API.request("live/manifest") }

  /// `GET /api/live/model`. Without compression the length on the wire is the file's own.
  static func modelRequest(_ size: Int) -> URLRequest {
    var request = API.request("live/model", query: ["size": String(size)])
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    return request
  }

  /// True when the phone has the graph the server offers, false when it offers none. An error
  /// may be `notAllowed`; every other one leaves the installed graph in use.
  static func run(
    size: Int, store: LiveModelStore, manifest: () async throws -> Data,
    model: (LiveModelRelease.Graph) async throws -> Data
  ) async throws -> Bool {
    guard let release = try LiveModelRelease.parse(try await manifest()),
      let graph = release.graph(size)
    else { return false }
    try store.save(trackTemperature: release.trackTemperature)
    if store.has(graph, version: release.version) { return true }
    try store.install(graph, version: release.version, model: try await model(graph))
    return true
  }

  /// The server keeps the live scan closed for this person. Another try does not help.
  static func notAllowed(_ error: Error) -> Bool {
    switch error as? APIError {
    case .signInRequired, .server(401, _), .server(403, _): return true
    default: return false
    }
  }
}
