import Foundation

enum AquaRelease {
  /// A lowercase SHA-256 hex digest, or nil.
  static func digest(_ text: String) -> String? {
    let lower = text.lowercased()
    guard lower.utf8.count == 64, lower.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
    return lower
  }
}

/// How to feed one Aqua model, read from its sidecar: class order, input size, the eval
/// resize, normalization and the optional MaxLogit floor. The rules are Android's
/// (`AquaModelManager.validClasses`, `AquaClassifier`, `AquaOodGate`).
struct AquaProfile: Equatable {
  let classNames: [String]
  let inputSize: Int
  let resizeRatio: Double
  let mean: [Float]
  let std: [Float]
  /// The MaxLogit floor fitted by notebook §5; nil when the sidecar declares none.
  let oodFloor: Float?
  /// The logit column left out of the OOD score (`not_a_plant` under `plant_only`).
  let oodExcluded: Int?

  init(classes: AquaJSON, version: String) throws {
    guard let names = classes["class_names"]?.array, !names.isEmpty else {
      throw APIError.invalid
    }
    var keys = [String]()
    for entry in names {
      guard let key = entry.string, !key.isEmpty,
        key == key.trimmingCharacters(in: .whitespacesAndNewlines), !keys.contains(key)
      else { throw APIError.invalid }
      keys.append(key)
    }
    // This build names, explains and stores only the classes it knows: a model with
    // another class set waits for an app that knows them.
    guard Set(keys) == Set(Diagnosis.labels) else { throw APIError.unavailable }
    guard classes["model_family"]?.string == "aqua", classes["model_version"]?.string == version
    else { throw APIError.invalid }

    guard let size = classes["training"]?["img_size"]?.number, size == size.rounded(),
      (1...4096).contains(size),
      let ratio = classes["training"]?["eval_resize_ratio"]?.number, (1...4).contains(ratio)
    else { throw APIError.invalid }

    guard let inference = classes["inference"], inference["layout"]?.string == "NHWC",
      inference["tta"]?.string == "none", inference["output_semantics"]?.string == "logits",
      let mean = Self.triple(inference["normalize_mean"], positive: false),
      let std = Self.triple(inference["normalize_std"], positive: true)
    else { throw APIError.invalid }

    var floor: Float?
    var excluded: Int?
    if let ood = classes["ood"], ood != .null {
      guard case .object = ood else { throw APIError.invalid }
      if let raw = ood["max_logit_floor"], raw != .null {
        guard let value = raw.number, value.isFinite else { throw APIError.invalid }
        switch ood["max_logit_scope"]?.string {
        case "plant_only":
          guard let column = keys.firstIndex(of: "not_a_plant") else { throw APIError.invalid }
          excluded = column
        case "all_classes": excluded = nil
        default: throw APIError.invalid
        }
        floor = Float(value)
      }
    }
    classNames = keys
    inputSize = Int(size)
    resizeRatio = ratio
    self.mean = mean
    self.std = std
    oodFloor = floor
    oodExcluded = excluded
  }

  private static func triple(_ value: AquaJSON?, positive: Bool) -> [Float]? {
    guard let values = value?.array, values.count == 3 else { return nil }
    let numbers = values.compactMap(\.number)
    guard numbers.count == 3, numbers.allSatisfy({ $0.isFinite && (!positive || $0 > 0) }) else {
      return nil
    }
    return numbers.map { Float($0) }
  }

  /// torchvision `Resize(int(inputSize * ratio))`: the short side becomes that size and the
  /// long side is truncated, `int(short_target * long / short)`.
  func resizedSize(width: Int, height: Int) -> (width: Int, height: Int) {
    let shortTarget = max(inputSize, Int(Double(inputSize) * resizeRatio))
    let short = min(width, height)
    let long = max(width, height)
    let longTarget = max(shortTarget, Int(Double(shortTarget) * Double(long) / Double(short)))
    return width <= height ? (shortTarget, longTarget) : (longTarget, shortTarget)
  }

  /// torchvision `CenterCrop`: `int(round((extent - crop) / 2))`, Python's round half to even.
  static func centerCropOffset(_ extent: Int, _ crop: Int) -> Int {
    Int((Double(extent - crop) / 2).rounded(.toNearestOrEven))
  }

  /// The notebook's Aqua view, `T.Resize(int(size * ratio))`, `T.CenterCrop(size)` and the
  /// normalization, on an interleaved RGB or RGBA photo: NHWC floats for the model.
  func input(_ pixels: [UInt8], channels: Int, width: Int, height: Int) -> [Float] {
    let target = resizedSize(width: width, height: height)
    let rgb = PilResize.resize(
      pixels, channels: channels, width: width, height: height, outWidth: target.width,
      outHeight: target.height)
    let left = Self.centerCropOffset(target.width, inputSize)
    let top = Self.centerCropOffset(target.height, inputSize)
    var out = [Float](repeating: 0, count: inputSize * inputSize * 3)
    for y in 0..<inputSize {
      for x in 0..<inputSize {
        let source = ((top + y) * target.width + left + x) * 3
        let o = (y * inputSize + x) * 3
        for c in 0..<3 {
          out[o + c] = (Float(rgb[source + c]) / 255 - mean[c]) / std[c]
        }
      }
    }
    return out
  }

  /// True when the frame's highest scored logit is under the floor: it looks like none of
  /// the conditions the model knows (Android's `AquaOodGate.rejects`).
  func outOfDistribution(_ logits: [Float]) -> Bool {
    guard let floor = oodFloor else { return false }
    var best: Float?
    for i in logits.indices where i != oodExcluded { best = max(best ?? logits[i], logits[i]) }
    return best.map { $0 < floor } ?? false
  }
}

/// Turns Aqua's logits into the answer the result screen shows, as Android's
/// `AquaInference.buildResponse` does.
enum AquaVerdict {
  /// The local blur gate refused the photo before the model ran.
  static var blurry: Diagnosis {
    Diagnosis(
      class_name: "unknown", confidence: 0, warnings: ["offline_aqua", "blurry_image"],
      family: "aqua")
  }

  static func diagnosis(logits: [Float], profile: AquaProfile) throws -> Diagnosis {
    guard logits.count == profile.classNames.count, let best = logits.max(),
      logits.allSatisfy({ $0.isFinite })
    else { throw APIError.invalid }
    // Live inference reuses the logits buffer. Build only the escaping result.
    var probs = [String: Float](minimumCapacity: logits.count)
    var sum: Float = 0
    for i in logits.indices {
      let weight = exp(logits[i] - best)
      sum += weight
      probs[profile.classNames[i]] = weight
    }
    for key in profile.classNames { probs[key] = probs[key]! / sum }
    let top = profile.classNames.sorted { probs[$0]! > probs[$1]! }.prefix(3).map {
      Diagnosis.Candidate(class: $0, confidence: probs[$0]!)
    }
    let key = top[0].class
    let naturalNap = key == "not_a_plant"
    if profile.outOfDistribution(logits) && !naturalNap {
      // Like the server's OOD refusal: the probabilities stay as diagnostics, every claim
      // of an accepted diagnosis (name, care, health) is withheld.
      return Diagnosis(
        class_name: key, disease_name: "Unidentified condition",
        disease_name_ru: "Не удалось определить", confidence: top[0].confidence,
        all_probs: probs, top_k: Array(top), warnings: ["offline_aqua", "aqua_ood_gated"],
        abstained: true, abstention_reason: "ood", verdict_status: "abstained", family: "aqua",
        is_healthy: false)
    }
    return Diagnosis(
      class_name: key, disease_name: names[key]?[0], disease_name_ru: names[key]?[1],
      confidence: top[0].confidence, all_probs: probs, top_k: Array(top),
      warnings: ["offline_aqua"], abstained: naturalNap,
      abstention_reason: naturalNap ? "not_a_plant" : nil,
      verdict_status: naturalNap ? "abstained" : "accepted", family: "aqua",
      is_healthy: key == "healthy")
  }
}
