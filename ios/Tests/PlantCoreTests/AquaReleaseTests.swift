import Foundation
import XCTest

@testable import PlantCore

/// The Aqua manifest, sidecar profile, resize and verdict, against the server's own forms.
final class AquaReleaseTests: XCTestCase {
  /// `/api/aqua/manifest` as production served it for 2.7.6 (2026-12-20).
  static let manifest = #"""
    {"available":true,"version":"2.7.6","sha256":"c2e13af4cedcd5667a4aa477b41b0fc3663538156ba7cdeae01d982c76a34f40","classes_sha256":"92f3bb8e8a9094d937ffca482ab9cc49d5a4875ec40a7e67e89645cd877d9930","bundle_sha256":"21391b38ed4b59263c136669bf50c727458817b1e79454549bc6ca8896acd667","bundle_schema_version":1,"size_bytes":6125172,"classes":{"model_version":"2.7.6","model_family":"aqua","architecture":"mobilenetv3_small","class_names":["gray_mold_botrytis","healthy","leaf_scorch_underwatering","leaf_spot","not_a_plant","nutrient_deficiency","pests","powdery_mildew","viral_disease"],"training":{"img_size":224,"eval_resize_ratio":1.05,"distilled_from":"dinov2_vits14"},"inference":{"layout":"NHWC","normalize_mean":[0.485,0.456,0.406],"normalize_std":[0.229,0.224,0.225],"tta":"none","output_semantics":"logits"},"ood":{"score":"max_logit","max_logit_floor":2.0965120911598207,"max_logit_scope":"plant_only","target_plant_fpr":0.05,"fit_source":"torch_fp32_student","fit_split":"temperature_cal","preprocess":"resize_short_side_eval_ratio_center_crop","calibration":{"plant_n":822,"nap_n":294,"plant_p05":2.0965120911598207,"plant_p50":4.334108829498291,"nap_p50":0.31576552987098694,"separation_p50":4.018343299627304,"val_realworld_plant_false_reject":0.06533575317604355,"val_realworld_missed_nap_caught":0.21052631578947367,"val_realworld_missed_nap_n":38}}}}
    """#

  /// Python's `json.dumps(classes, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`
  /// of the manifest above; its SHA-256 is the manifest's `classes_sha256`.
  static let canonicalClasses = #"""
    {"architecture":"mobilenetv3_small","class_names":["gray_mold_botrytis","healthy","leaf_scorch_underwatering","leaf_spot","not_a_plant","nutrient_deficiency","pests","powdery_mildew","viral_disease"],"inference":{"layout":"NHWC","normalize_mean":[0.485,0.456,0.406],"normalize_std":[0.229,0.224,0.225],"output_semantics":"logits","tta":"none"},"model_family":"aqua","model_version":"2.7.6","ood":{"calibration":{"nap_n":294,"nap_p50":0.31576552987098694,"plant_n":822,"plant_p05":2.0965120911598207,"plant_p50":4.334108829498291,"separation_p50":4.018343299627304,"val_realworld_missed_nap_caught":0.21052631578947367,"val_realworld_missed_nap_n":38,"val_realworld_plant_false_reject":0.06533575317604355},"fit_source":"torch_fp32_student","fit_split":"temperature_cal","max_logit_floor":2.0965120911598207,"max_logit_scope":"plant_only","preprocess":"resize_short_side_eval_ratio_center_crop","score":"max_logit","target_plant_fpr":0.05},"training":{"distilled_from":"dinov2_vits14","eval_resize_ratio":1.05,"img_size":224}}
    """#

  private func release(_ text: String = manifest) throws -> AquaRelease {
    try XCTUnwrap(AquaRelease.parse(Data(text.utf8)))
  }

  private func replacing(_ old: String, with new: String) -> String {
    Self.manifest.replacingOccurrences(of: old, with: new)
  }

  func testTheLiveManifestReadsAsTheServerHashesIt() throws {
    let r = try release()
    XCTAssertEqual(r.version, "2.7.6")
    XCTAssertEqual(r.modelSha, "c2e13af4cedcd5667a4aa477b41b0fc3663538156ba7cdeae01d982c76a34f40")
    XCTAssertEqual(r.sizeBytes, 6_125_172)
    XCTAssertEqual(String(decoding: r.canonicalClasses, as: UTF8.self), Self.canonicalClasses)
    // Hashed, these bytes give the manifest's bundle_sha256 (checked against the server).
    let hex = r.bundleDigestInput.map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(
      hex,
      "706c616e74766973696f6e2d617175612d62756e646c652d763100"
        + "c2e13af4cedcd5667a4aa477b41b0fc3663538156ba7cdeae01d982c76a34f40"
        + "92f3bb8e8a9094d937ffca482ab9cc49d5a4875ec40a7e67e89645cd877d9930")
  }

  func testTheProfileComesFromTheSidecar() throws {
    let p = try release().profile
    XCTAssertEqual(p.classNames, Diagnosis.labels)
    XCTAssertEqual(p.inputSize, 224)
    XCTAssertEqual(p.resizeRatio, 1.05)
    XCTAssertEqual(p.mean, [0.485, 0.456, 0.406])
    XCTAssertEqual(p.std, [0.229, 0.224, 0.225])
    XCTAssertEqual(try XCTUnwrap(p.oodFloor), 2.0965121, accuracy: 1e-6)
    XCTAssertEqual(p.oodExcluded, 4)
    // A 1600 x 1200 crop: short side int(224 * 1.05) = 235, long int(235 * 4 / 3) = 313.
    XCTAssertTrue(p.resizedSize(width: 1600, height: 1200) == (313, 235))
    XCTAssertTrue(p.resizedSize(width: 1200, height: 1600) == (235, 313))
    // Python rounds half to even: (313 - 224) / 2 = 44.5 gives 44.
    XCTAssertEqual(AquaProfile.centerCropOffset(313, 224), 44)
    XCTAssertEqual(AquaProfile.centerCropOffset(235, 224), 6)
  }

  func testWithdrawnAndOtherSchemas() throws {
    XCTAssertNil(try AquaRelease.parse(Data(#"{"available":false}"#.utf8)))
    XCTAssertThrowsError(try AquaRelease.parse(Data(replacing("\"bundle_schema_version\":1", with: "\"bundle_schema_version\":2").utf8))) {
      guard case APIError.unavailable? = $0 as? APIError else { return XCTFail("\($0)") }
    }
    // A class this build cannot name waits for an app update.
    XCTAssertThrowsError(try AquaRelease.parse(Data(replacing("\"viral_disease\"", with: "\"rust\"").utf8))) {
      guard case APIError.unavailable? = $0 as? APIError else { return XCTFail("\($0)") }
    }
  }

  func testAMalformedSidecarIsRefused() {
    let broken = [
      replacing("\"model_version\":\"2.7.6\"", with: "\"model_version\":\"2.7.5\""),
      replacing("\"model_family\":\"aqua\"", with: "\"model_family\":\"gamma\""),
      replacing("\"layout\":\"NHWC\"", with: "\"layout\":\"NCHW\""),
      replacing("\"output_semantics\":\"logits\"", with: "\"output_semantics\":\"probabilities\""),
      replacing("\"img_size\":224", with: "\"img_size\":224.5"),
      replacing("\"eval_resize_ratio\":1.05", with: "\"eval_resize_ratio\":\"1.05\""),
      replacing("\"normalize_std\":[0.229,0.224,0.225]", with: "\"normalize_std\":[0.229,0,0.225]"),
      replacing("\"max_logit_scope\":\"plant_only\"", with: "\"max_logit_scope\":\"leaves\""),
      replacing("\"healthy\",\"leaf_scorch", with: "\"healthy\",\"healthy\",\"leaf_scorch"),
      replacing("\"sha256\":\"c2e1", with: "\"sha256\":\"zze1"),
      replacing("\"size_bytes\":6125172", with: "\"size_bytes\":-1"),
      Self.manifest + ",",
    ]
    for text in broken {
      XCTAssertThrowsError(try AquaRelease.parse(Data(text.utf8)), text)
    }
  }

  func testWithoutAFloorThereIsNoOutOfDistributionGate() throws {
    let p = try release(replacing("\"max_logit_floor\":2.0965120911598207,", with: "\"max_logit_floor\":null,"))
      .profile
    XCTAssertNil(p.oodFloor)
    XCTAssertFalse(p.outOfDistribution([0, 0, 0, 0, 9, 0, 0, 0, 0]))
  }

  func testJSONKeepsNumberTextAndEscapesLikePython() throws {
    let json = try AquaJSON.parse(Data(#"{"b":[1.50,-0,2e-7],"a":"é\"\\\n\u0001\/"}"#.utf8))
    XCTAssertEqual(json.canonical, #"{"a":"é\"\\\n\u0001/","b":[1.50,-0,2e-7]}"#)
    for bad in ["{\"a\":01}", "[1,]", "{\"a\" 1}", "[NaN]", "\"\u{01}\"", "[1] x", "\"\\ud800\""] {
      XCTAssertThrowsError(try AquaJSON.parse(Data(bad.utf8)), bad)
    }
  }

  func testTheModelViewMatchesTheNotebook() throws {
    let text = replacing("\"img_size\":224", with: "\"img_size\":20")
      .replacingOccurrences(of: "\"eval_resize_ratio\":1.05", with: "\"eval_resize_ratio\":1.25")
    let p = try release(text).profile
    let width = 96
    let height = 64
    var rgba = [UInt8]()
    for y in 0..<height {
      for x in 0..<width {
        rgba += [UInt8((x * 7 + y * 3) % 256), UInt8((x * x + y) % 256), UInt8((x * y) % 256), 255]
      }
    }
    let input = p.input(rgba, channels: 4, width: width, height: height)
    // Pillow: resize to 37 x 25, crop (8, 2, 28, 22), normalize.
    XCTAssertEqual(input.count, 1200)
    XCTAssertEqual(input[0], 0.77617947, accuracy: 1e-5)
    XCTAssertEqual(input[1], 0.87044818, accuracy: 1e-5)
    XCTAssertEqual(input[2], 0.40906318, accuracy: 1e-5)
    XCTAssertEqual(input[1199], 0.51363834, accuracy: 1e-5)
    XCTAssertEqual(Double(input.reduce(0, +)), 202.40173823, accuracy: 1e-2)
  }

  func testVerdicts() throws {
    let p = try release().profile
    // Order: gray_mold, healthy, scorch, leaf_spot, not_a_plant, nutrient, pests, mildew, viral.
    let healthy = try AquaVerdict.diagnosis(logits: [0, 6, 1, 0, 0, 0, 0, 0, 0], profile: p).validated()
    XCTAssertEqual(healthy.class_name, "healthy")
    XCTAssertEqual(healthy.is_healthy, true)
    XCTAssertNil(healthy.reason)
    XCTAssertTrue(healthy.offline)
    XCTAssertEqual(healthy.top_k?.count, 3)

    let nap = try AquaVerdict.diagnosis(logits: [0, 0.5, 0, 0, 5, 0, 0, 0, 0], profile: p).validated()
    XCTAssertEqual(nap.reason, "not_a_plant")
    XCTAssertFalse(nap.flags.contains("aqua_ood_gated"), "A natural not_a_plant keeps its own copy")

    // Every plant logit under the 2.0965 floor: refused as out of distribution.
    let ood = try AquaVerdict.diagnosis(logits: [0.2, 1.5, 1.0, 0.4, 0.1, 0.3, 0, 0, 0], profile: p)
      .validated()
    XCTAssertEqual(ood.reason, "ood")
    XCTAssertEqual(ood.is_healthy, false)
    XCTAssertEqual(ood.flags, ["offline_aqua", "aqua_ood_gated"])
    XCTAssertEqual(ood.class_name, "healthy", "The probabilities stay as diagnostics")

    XCTAssertThrowsError(try AquaVerdict.diagnosis(logits: [0, 1], profile: p))
    XCTAssertThrowsError(
      try AquaVerdict.diagnosis(logits: [.nan, 1, 0, 0, 0, 0, 0, 0, 0], profile: p))
  }
}
