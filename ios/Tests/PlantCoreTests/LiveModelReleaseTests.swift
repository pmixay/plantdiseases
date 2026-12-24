import XCTest

@testable import PlantCore

/// The detector's manifest, its digests and the files on the phone: the rules of Android's
/// `LiveManifestTest`, `LiveModelManagerTest` and `LiveModelRepositoryTest`.
final class LiveModelReleaseTests: XCTestCase {
  private let bytes = Data("a detector graph".utf8)
  private var sha: String { testSha256(bytes) }

  /// A manifest of a small made-up graph whose digests all fit.
  private func manifest(tuning: String = "", edit: (inout [String: Any]) -> Void = { _ in })
    throws -> Data
  {
    var models = [String: Any]()
    for size in LiveModelRelease.sizes {
      let classes: [String: Any] = [
        "class_names": ["plant_leaf"], "graph_sha256": ["320": sha, "640": sha],
        "inference": [
          "layout": "NHWC", "normalize_mean": [0, 0, 0], "normalize_std": [1, 1, 1],
          "output_semantics": "boxes_cxcywh_score_pixels",
        ] as [String: Any], "model_family": "live_detector", "model_version": "2.7.6",
        "training": ["img_size": size],
      ]
      let text = try JSONSerialization.data(withJSONObject: classes)
      let classesSha = testSha256(Data(try AquaJSON.parse(text).canonical.utf8))
      models[String(size)] = [
        "sha256": sha, "size_bytes": bytes.count, "filename": "detector_\(size).tflite",
        "classes_sha256": classesSha,
        "bundle_sha256": testSha256(
          LiveModelRelease.bundleDigestInput(modelSha: sha, classesSha: classesSha)),
        "classes": classes,
      ]
    }
    var root: [String: Any] = [
      "available": true, "bundle_schema_version": 1, "version": "2.7.6", "models": models,
    ]
    if !tuning.isEmpty {
      root["tuning"] = try JSONSerialization.jsonObject(with: Data(tuning.utf8))
    }
    edit(&root)
    return try JSONSerialization.data(withJSONObject: root)
  }

  /// Changes one field of the 320 graph, by its path below `models`.
  private func changed(_ path: [String], _ value: Any?) throws -> Data {
    func set(_ object: Any?, _ path: ArraySlice<String>) -> Any? {
      guard let key = path.first else { return value }
      var next = object as? [String: Any] ?? [:]
      next[key] = set(next[key], path.dropFirst())
      return next
    }
    return try manifest { $0 = set($0, (["models", "320"] + path)[...]) as! [String: Any] }
  }

  func testOnlyACompleteMatchingReleaseIsOffered() throws {
    let release = try XCTUnwrap(try LiveModelRelease.parse(try manifest()))
    XCTAssertEqual(release.version, "2.7.6")
    XCTAssertEqual(release.graph(320)?.size, 320)
    XCTAssertEqual(release.graph(640)?.sizeBytes, bytes.count)
    XCTAssertNil(release.graph(480))
    XCTAssertNil(try LiveModelRelease.parse(Data(#"{"available":false}"#.utf8)))
    XCTAssertThrowsError(try LiveModelRelease.parse(Data(#"{"available":true}"#.utf8)))
    XCTAssertThrowsError(try LiveModelRelease.parse(try manifest { $0["version"] = "2.7.7" }))
    XCTAssertThrowsError(try LiveModelRelease.parse(try manifest { $0["version"] = " " }))
    XCTAssertThrowsError(
      try LiveModelRelease.parse(try manifest { $0["bundle_schema_version"] = 2 })
    ) {
      guard case APIError.unavailable = $0 else { return XCTFail("another schema is not broken") }
    }
    XCTAssertThrowsError(
      try LiveModelRelease.parse(
        try manifest {
          var models = $0["models"] as! [String: Any]
          models["640"] = nil
          $0["models"] = models
        }), "both graphs belong to a release")
  }

  func testEveryFieldOfAGraphIsChecked() throws {
    let other = String(repeating: "b", count: 64)
    let wrong: [([String], Any?)] = [
      (["filename"], "detector_640.tflite"),
      (["sha256"], ""), (["sha256"], other), (["sha256"], sha.uppercased()),
      (["bundle_sha256"], String(repeating: "z", count: 64)),
      (["classes_sha256"], nil),
      (["size_bytes"], 0), (["size_bytes"], 1.5), (["size_bytes"], 64 * 1024 * 1024 + 1),
      (["classes", "training", "img_size"], 640),
      (["classes", "graph_sha256", "640"], other),
      (["classes", "graph_sha256", "640"], nil),
      (["classes", "class_names"], ["leaf", "leaf"]),
      (["classes", "class_names"], [" "]), (["classes", "class_names"], [String]()),
      (["classes", "model_family"], "aqua"), (["classes", "model_version"], "2.7.5"),
      (["classes", "inference", "layout"], "NCHW"),
      (["classes", "inference", "output_semantics"], "boxes"),
      (["classes", "inference", "normalize_mean"], [0, 0]),
      (["classes", "inference", "normalize_std"], [1, 0, 1]),
      (["classes", "detector"], ["score_threshold": 1.5]),
      (["classes", "detector"], ["nms_iou_threshold": "0.5"]),
      (["classes", "detector"], ["max_detections": 0]),
    ]
    for (path, value) in wrong {
      XCTAssertThrowsError(
        try LiveModelRelease.parse(try changed(path, value)), "\(path) \(String(describing: value))")
    }
  }

  func testTheTrackTemperatureIsOptionalAndLimited() throws {
    func temperature(_ tuning: String) throws -> Float? {
      try LiveModelRelease.parse(try manifest(tuning: tuning))?.trackTemperature
    }
    XCTAssertEqual(try temperature(""), 1)
    XCTAssertEqual(try temperature("{}"), 1)
    XCTAssertEqual(try temperature(#"{"track_temperature":1.7}"#), 1.7)
    XCTAssertEqual(try temperature(#"{"track_temperature":0.5}"#), 0.5)
    XCTAssertEqual(try temperature(#"{"track_temperature":5}"#), 5)
    for wrong in ["0.49", "5.01", "0", "-1", "null", "\"2\""] {
      XCTAssertEqual(try temperature("{\"track_temperature\":\(wrong)}"), 1, wrong)
    }
  }

  /// The manifest that the server wrote for the 2.7.6 detector. Its digests prove that the
  /// phone hashes the same bytes.
  func testTheRealManifestCarriesItsOwnDigests() throws {
    let release = try XCTUnwrap(try LiveModelRelease.parse(Data(Self.real.utf8)))
    XCTAssertEqual(release.trackTemperature, 1)
    for graph in release.graphs {
      XCTAssertEqual(testSha256(Data(graph.classes.canonical.utf8)), graph.classesSha)
      XCTAssertEqual(
        testSha256(
          LiveModelRelease.bundleDigestInput(
            modelSha: graph.modelSha, classesSha: graph.classesSha)), graph.bundleSha)
      let profile = try LiveDetectorProfile(
        classes: graph.classes, size: graph.size, version: release.version,
        modelSha: graph.modelSha)
      XCTAssertEqual(profile.inputSize, graph.size)
      XCTAssertEqual(profile.scoreThreshold, 0.35)
      XCTAssertEqual(profile.nmsThreshold, 0.5)
      XCTAssertEqual(profile.maxDetections, 32)
      XCTAssertEqual(profile.std, [1, 1, 1])
      XCTAssertEqual(profile.partnerSha, release.graph(graph.size == 320 ? 640 : 320)?.modelSha)
    }
    XCTAssertEqual(release.graph(320)?.sizeBytes, 12_610_168)
  }

  // MARK: The files

  private func store() -> LiveModelStore {
    LiveModelStore(root: scratchFolder(self), sha256: testSha256)
  }

  private func installed(_ store: LiveModelStore, _ size: Int = 320) throws -> LiveModelStore.Installed {
    let release = try XCTUnwrap(try LiveModelRelease.parse(try manifest()))
    try store.install(try XCTUnwrap(release.graph(size)), version: release.version, model: bytes)
    return try XCTUnwrap(store.installed(size)?.graph)
  }

  func testAGraphStartsOnlyWhileItsFilesMatchTheirDigests() throws {
    let store = store()
    XCTAssertNil(store.installed(320))
    let graph = try installed(store)
    XCTAssertEqual(try Data(contentsOf: store.modelURL(graph)), bytes)
    XCTAssertEqual(store.installed(320)?.profile.inputSize, 320)
    XCTAssertNil(store.installed(640))
    try Data("a changed graph!".utf8).write(to: store.modelURL(graph))
    XCTAssertNil(store.installed(320))
    try bytes.write(to: store.modelURL(graph))
    XCTAssertNotNil(store.installed(320))
    let sidecar = store.modelURL(graph).deletingLastPathComponent()
      .appendingPathComponent("classes.json")
    let text = try String(contentsOf: sidecar, encoding: .utf8)
    try Data(text.replacingOccurrences(of: "NHWC", with: "NHWC ").utf8).write(to: sidecar)
    XCTAssertNil(store.installed(320))
  }

  func testAPointerNeverLeadsOutOfTheFolder() throws {
    let store = store()
    let graph = try installed(store)
    let pointer = store.root.appendingPathComponent("active_320.json")
    let text = try String(contentsOf: pointer, encoding: .utf8)
    for folder in ["../" + graph.folder, "..", String(graph.folder.dropLast())] {
      try Data(text.replacingOccurrences(of: graph.folder, with: folder).utf8).write(to: pointer)
      XCTAssertNil(store.installed(320), folder)
    }
  }

  func testAFailedInstallKeepsTheGraphInUse() throws {
    let store = store()
    let graph = try installed(store)
    let release = try XCTUnwrap(try LiveModelRelease.parse(try manifest()))
    let next = try XCTUnwrap(release.graph(320))
    XCTAssertThrowsError(try store.install(next, version: "2.7.6", model: bytes + [0]))
    XCTAssertThrowsError(
      try store.install(next, version: "2.7.6", model: Data(bytes.reversed())), "same size")
    XCTAssertThrowsError(try store.install(next, version: "2.7.7", model: bytes))
    let foreign = LiveModelRelease.Graph(
      size: next.size, modelSha: next.modelSha, classesSha: next.classesSha,
      bundleSha: String(repeating: "a", count: 64), sizeBytes: next.sizeBytes,
      classes: next.classes)
    XCTAssertThrowsError(try store.install(foreign, version: "2.7.6", model: bytes))
    XCTAssertEqual(store.installed(320)?.graph, graph)
  }

  func testCleanupKeepsThePreviousGenerationAndTheOtherSize() throws {
    let store = store()
    let files = FileManager.default
    func folder(_ size: Int, _ time: Double) throws -> URL {
      let name = String(repeating: "a", count: 64) + "-" + UUID().uuidString.lowercased()
      let url = store.root.appendingPathComponent(name, isDirectory: true)
      try files.createDirectory(at: url, withIntermediateDirectories: true)
      try Data([1]).write(to: url.appendingPathComponent(LiveModelRelease.fileName(size)))
      try files.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: url.path)
      return url
    }
    let current = try folder(320, 1000)
    let older = try folder(320, 2000)
    let previous = try folder(320, 3000)
    let other = try folder(640, 1000)
    let staging = store.root.appendingPathComponent(".\(current.lastPathComponent).tmp")
    try files.createDirectory(at: staging, withIntermediateDirectories: true)
    store.prune(size: 320, active: current.lastPathComponent)
    XCTAssertEqual(
      [current, older, previous, other, staging].map { files.fileExists(atPath: $0.path) },
      [true, false, true, true, false])
  }

  // MARK: The sync

  func testTheDetectorIsInstalledOnceAndThenStartsWithoutTheNetwork() async throws {
    let store = store()
    var downloads = 0
    func sync(_ manifest: Data) async throws -> Bool {
      try await LiveModelSync.run(size: 320, store: store, manifest: { manifest }) { graph in
        downloads += 1
        XCTAssertEqual(graph.size, 320)
        return self.bytes
      }
    }
    let none = try await sync(Data(#"{"available":false}"#.utf8))
    XCTAssertFalse(none)
    XCTAssertEqual(store.trackTemperature, 1)
    let first = try await sync(try manifest(tuning: #"{"track_temperature":1.5}"#))
    XCTAssertTrue(first)
    XCTAssertEqual(store.trackTemperature, 1.5)
    let second = try await sync(try manifest())
    XCTAssertTrue(second)
    XCTAssertEqual(downloads, 1)
    // The server took the setting back.
    XCTAssertEqual(store.trackTemperature, 1)
    do {
      _ = try await LiveModelSync.run(
        size: 320, store: store, manifest: { throw URLError(.notConnectedToInternet) },
        model: { _ in self.bytes })
      XCTFail("no manifest")
    } catch {
      XCTAssertFalse(LiveModelSync.notAllowed(error))
    }
    XCTAssertNotNil(store.installed(320))
  }

  func testAClosedLiveScanIsARefusalAndABusyServerIsNot() {
    for (status, refused) in [(401, true), (403, true), (429, false), (500, false), (404, false)] {
      let error = APIError(status: status, body: Data("{}".utf8), throttled: true)
      XCTAssertEqual(LiveModelSync.notAllowed(error), refused, "\(status)")
    }
    XCTAssertFalse(LiveModelSync.notAllowed(APIError.invalid))
  }

  func testTheRequestsNameTheirSizeAndRefuseCompression() {
    XCTAssertEqual(LiveModelSync.manifestRequest.url?.path, "/api/live/manifest")
    let model = LiveModelSync.modelRequest(640)
    XCTAssertEqual(model.url?.query, "size=640")
    XCTAssertEqual(model.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
    XCTAssertTrue(API.scoped(model))
  }

  private static let real = ##"""
    {"available":true,"bundle_schema_version":1,"default_input_size":320,"models":{"320":{
    "bundle_sha256":"8c997c86eb241bed6806ce96cb29a0ff1ded248caa639c9791cb03c139a3732e","classes":{
    "class_names":["plant_leaf"],"detector":{"max_detections":32,"nms_iou_threshold":0.5,
    "score_threshold":0.35},"detector_classes":["plant_leaf"],"graph_sha256":{
    "320":"e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
    "640":"8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d"},"inference":{
    "layout":"NHWC","letterbox":{"padding":114,"resize":"aspect_preserving_center"},
    "normalize_mean":[0.0,0.0,0.0],"normalize_std":[1.0,1.0,1.0],
    "output_semantics":"boxes_cxcywh_score_pixels"},"model_family":"live_detector",
    "model_version":"2.7.6","training":{"img_size":320,"input_sizes":[320,640]}},
    "classes_sha256":"ce1531e7549f0d4762fdf8adfe496e8f38d876a806e881fe6bb5d30471a72357",
    "filename":"detector_320.tflite",
    "sha256":"e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
    "size_bytes":12610168},"640":{
    "bundle_sha256":"0d943963020d8251208009896c05efdc00d1e3f37abd4b43bbfac785c120c64a","classes":{
    "class_names":["plant_leaf"],"detector":{"max_detections":32,"nms_iou_threshold":0.5,
    "score_threshold":0.35},"detector_classes":["plant_leaf"],"graph_sha256":{
    "320":"e13835b6592edf3cccb00db56b86993c8f914d71682e6b0548c6169e1508703e",
    "640":"8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d"},"inference":{
    "layout":"NHWC","letterbox":{"padding":114,"resize":"aspect_preserving_center"},
    "normalize_mean":[0.0,0.0,0.0],"normalize_std":[1.0,1.0,1.0],
    "output_semantics":"boxes_cxcywh_score_pixels"},"model_family":"live_detector",
    "model_version":"2.7.6","training":{"img_size":640,"input_sizes":[320,640]}},
    "classes_sha256":"f537c10a61bb25a46542dc2ada807817c4e79cd57934defc94d894f6d9f739ac",
    "filename":"detector_640.tflite",
    "sha256":"8484a0fc585285a1294190dff9f996102c87a11b7d9896fc842fe835f6aec17d",
    "size_bytes":12685768}},"version":"2.7.6"}
    """##
}
