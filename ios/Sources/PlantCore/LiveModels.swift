import Foundation

struct LiveThresholds: Equatable {
  let score: Float
  let iou: Float
  let limit: Int
}

/// Fresh authorized detector thresholds and release bindings for this pass.
struct LiveRelease {
  let version: String
  let graph: String
  let partner: String
  let bytes: Int
  let classes: Data
  let classesDigest: String
  let bundleDigest: String
  let thresholds: LiveThresholds
  let mean: [Float]
  let std: [Float]
  /// A server setting beside the model: how much to soften a leaf's fused probabilities.
  let trackTemperature: Double
  let views: Int

  static func parse(_ data: Data) throws -> LiveRelease? {
    let json = try AquaJSON.parse(data)
    guard let available = json["available"]?.bool else { throw APIError.invalid }
    if !available { return nil }
    guard json["bundle_schema_version"]?.number == 1,
      let version = json["version"]?.string, !version.isEmpty,
      let small = json["models"]?["320"], let large = json["models"]?["640"],
      let partner = small["sha256"]?.string.flatMap(AquaRelease.digest),
      let graph = large["sha256"]?.string.flatMap(AquaRelease.digest),
      let count = large["size_bytes"]?.number, count.rounded() == count,
      (1...Double(64 * 1024 * 1024)).contains(count),
      let classes = large["classes"], classes["model_family"]?.string == "live_detector",
      classes["model_version"]?.string == version, classes["training"]?["img_size"]?.number == 640,
      classes["graph_sha256"]?["640"]?.string == graph,
      classes["graph_sha256"]?["320"]?.string == partner,
      small["classes"]?["graph_sha256"] == classes["graph_sha256"],
      let classesDigest = large["classes_sha256"]?.string.flatMap(AquaRelease.digest),
      let bundleDigest = large["bundle_sha256"]?.string.flatMap(AquaRelease.digest),
      let inference = classes["inference"], inference["layout"]?.string == "NHWC",
      inference["output_semantics"]?.string == "boxes_cxcywh_score_pixels",
      inference["normalize_mean"]?.array?.count == 3, inference["normalize_std"]?.array?.count == 3,
      let mean = inference["normalize_mean"]?.array?.compactMap(\.number), mean.count == 3,
      let std = inference["normalize_std"]?.array?.compactMap(\.number), std.count == 3,
      mean.allSatisfy({ Float($0).isFinite }), std.allSatisfy({ Float($0).isFinite && Float($0) > 0 })
    else { throw APIError.invalid }
    let detector = classes["detector"]
    if let detector {
      guard case .object = detector else { throw APIError.invalid }
    }
    let score = detector?["score_threshold"] ?? .number("0.35")
    let iou = detector?["nms_iou_threshold"] ?? .number("0.5")
    let limit = detector?["max_detections"] ?? .number("32")
    guard let s = score.number, (0...1).contains(s), let i = iou.number, (0...1).contains(i),
      let n = limit.number, (1...256).contains(n), n.rounded() == n
    else { throw APIError.invalid }
    let temperature = json["tuning"]?["track_temperature"]?.number ?? 1
    let views = json["tuning"]?["views"]?.number ?? 1
    return LiveRelease(
      version: version, graph: graph, partner: partner, bytes: Int(count),
      classes: Data(classes.canonical.utf8), classesDigest: classesDigest, bundleDigest: bundleDigest,
      thresholds: LiveThresholds(score: Float(s), iou: Float(i), limit: Int(n)),
      mean: mean.map { Float($0) }, std: std.map { Float($0) },
      trackTemperature: (0.5...5).contains(temperature) ? temperature : 1,
      views: views.rounded() == views ? Int(min(3, max(1, views))) : 1)
  }

  var digestInput: Data {
    var bytes = Data("plantvision-live-detector-v1\u{0}".utf8)
    for hex in [graph, classesDigest] {
      let chars = Array(hex.utf8)
      guard chars.count == 64 else { return Data() }
      for i in stride(from: 0, to: 64, by: 2) {
        guard let byte = UInt8(String(decoding: chars[i..<(i + 2)], as: UTF8.self), radix: 16)
        else { return Data() }
        bytes.append(byte)
      }
    }
    return bytes
  }
}

struct LivePack {
  struct Member {
    let path: String
    let range: Range<Int>
    let digest: String
  }

  enum Model: String {
    case aqua, detector

    var paths: [String] {
      let prefix = self == .aqua ? ["release.json", "aqua.json"] : ["release.json"]
      return prefix + [rawValue + ".f32"] +
        ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"]
          .map { rawValue + ".mlpackage/" + $0 }
    }
    var route: String { self == .aqua ? "aqua/coreml/" : "live/coreml/" }
  }

  let model: Model
  let version: String
  let bundle: String
  let digest: String
  let bytes: Int
  let members: [Member]
  let header: Data

  static func parse(_ data: Data, release: LiveRelease? = nil) throws -> LivePack? {
    guard data.count <= 16384 else { throw APIError.invalid }
    let json = try AquaJSON.parse(data)
    guard let available = json["available"]?.bool else { throw APIError.invalid }
    if !available { return nil }
    let model: Model = release == nil ? .aqua : .detector
    let paths = model.paths
    guard case .object(var fields) = json, json["schema"]?.number == 2,
      json["model"]?.string == model.rawValue,
      let version = json["version"]?.string, !version.isEmpty,
      let bundle = json["bundle_id"]?.string.flatMap(AquaRelease.digest),
      let sources = json["sources"],
      let digest = json["sha256"]?.string.flatMap(AquaRelease.digest),
      let probe = json["probe"], probe["pattern"]?.string == "xy-v1",
      probe["pixel_atol"]?.number == 2, probe["rtol"]?.number == 0.01,
      probe["score_atol"]?.number == 0.01, probe["logit_atol"]?.number == 0.05,
      let entries = json["members"]?.array, entries.count == paths.count
    else { throw APIError.invalid }
    if let release {
      guard version == release.version, sources["live_detector_640"]?.string == release.graph,
        sources["live_detector_320"]?.string == release.partner,
        ["detector", "live_onnx", "live_classes"].allSatisfy({
          sources[$0]?.string.flatMap(AquaRelease.digest) != nil
        }) else { throw APIError.invalid }
    } else {
      guard sources["aqua_onnx"]?.string.flatMap(AquaRelease.digest) != nil else { throw APIError.invalid }
    }
    var members = [Member]()
    var start = 0
    for (entry, path) in zip(entries, paths) {
      let limit = path.hasSuffix(".json") ? 65536 : 16 * 1024 * 1024
      guard entry["path"]?.string == path,
        let hash = entry["sha256"]?.string.flatMap(AquaRelease.digest),
        let size = entry["size_bytes"]?.number, size.rounded() == size,
        (1...Double(limit)).contains(size), path != "aqua.json" || hash == sources["aqua_classes"]?.string
      else { throw APIError.invalid }
      members.append(Member(path: path, range: start..<(start + Int(size)), digest: hash))
      start += Int(size)
    }
    guard start <= 32 * 1024 * 1024, json["size_bytes"]?.number == Double(start),
      members[paths.count - 4].range.count == (model == .aqua ? Diagnosis.labels.count : 42000) * 4
    else { throw APIError.invalid }
    for key in ["members", "size_bytes", "sha256"] { fields.removeValue(forKey: key) }
    return LivePack(model: model, version: version, bundle: bundle, digest: digest, bytes: start, members: members,
                    header: Data(AquaJSON.object(fields).canonical.utf8))
  }

  static func checkPackage(_ data: Data) throws {
    let json = try AquaJSON.parse(data)
    let model = "com.apple.CoreML/model.mlmodel"
    guard let root = json["rootModelIdentifier"]?.string,
      case .object(let entries)? = json["itemInfoEntries"], entries.count == 2,
      entries[root]?["path"]?.string == model,
      Set(entries.values.compactMap { $0["path"]?.string }) == [model, "com.apple.CoreML/weights"]
    else { throw APIError.invalid }
  }
}

struct LiveBackend: Codable {
  enum Path: String, Codable { case vision, direct }
  struct Operation: Codable {
    let index: Int
    let name, device: String
    let cost: Double?
  }
  var name = "all"
  var path = Path.vision
  var visionMS, directMS, neuralMS: Double?
  var counts = [String: Int]()
  var outsideANE = [Operation]()
  var warmMS: Double { (path == .vision ? visionMS : directMS) ?? 0 }

  static func choose(vision: Double?, direct: Double?) throws -> Path {
    if let vision, direct.map({ vision <= 1.2 * $0 }) ?? true { return .vision }
    guard direct != nil else { throw APIError.invalid }
    return .direct
  }

  static func agrees(logit: Float, expected: Float) -> Bool {
    logit.isFinite && expected.isFinite && abs(expected - logit) <= 0.05 + abs(expected) * 0.01
  }
}
