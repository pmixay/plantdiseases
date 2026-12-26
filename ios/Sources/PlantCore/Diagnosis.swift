import Foundation

struct Diagnosis: Codable {
  struct Candidate: Codable {
    let `class`: String
    let confidence: Float
    var name_en: String?
    var name_ru: String?
    var is_healthy: Bool?
  }
  /// The conformal set. The server marks it advisory: it lists classes the model cannot
  /// rule out, it is not a coverage promise.
  struct Prediction: Codable {
    struct Item: Codable {
      let `class`: String
      var name_en: String?
      var name_ru: String?
    }
    var classes: [String]?
    var coverage: Float?
    var method: String?
    var advisory: Bool?
    var items: [Item]?
  }
  /// The leaf boxes of Stage 1, in the pixel space of the image the server saw.
  struct Detection: Codable {
    struct Region: Codable {
      let x: Int
      let y: Int
      let width: Int
      let height: Int
    }
    var is_diseased: Bool?
    var image_width: Int?
    var image_height: Int?
    var regions: [Region]?
    var primary_region: Region?
  }
  /// The species PlantNet recognised next to the diagnosis.
  struct Species: Codable {
    struct Match: Codable {
      var scientific_name: String?
      var common_name: String?
      var score: Float?
    }
    var available: Bool?
    var source: String?
    var best: Match?
    var candidates: [Match]?
  }
  static let labels = [
    "gray_mold_botrytis", "healthy", "leaf_scorch_underwatering", "leaf_spot",
    "not_a_plant", "nutrient_deficiency", "pests", "powdery_mildew", "viral_disease",
  ]
  var available: Bool?
  var class_name: String?
  var disease_name: String?
  var disease_name_ru: String?
  var confidence: Float?
  var description: String?
  var description_ru: String?
  var treatment: [String]?
  var treatment_ru: [String]?
  var prevention: [String]?
  var prevention_ru: [String]?
  var all_probs: [String: Float]?
  var top_k: [Candidate]?
  var prediction_set: Prediction?
  var warnings: [String]?
  var abstained: Bool?
  var abstention_reason: String?
  var verdict_status: String?
  var family: String?
  var is_healthy: Bool?
  // Added after the first release of the file: every field is optional so a garden.json
  // written by an older build keeps decoding.
  var severity: String?
  var detection: Detection?
  var species: Species?
  var toxic_to_pets: Bool?
  var toxic_species_list: [String]?
  var toxicity_source: String?
  /// The community publication capability of this response (not the feedback receipt).
  var scan_id: String?
  /// One-use, 30 day capability for anonymous feedback on this response.
  var feedback_receipt: String?
  var is_repeat: Bool?
  var requested_family: String?
  var family_fallback_reason: String?
  var views: LeafViews?

  var reason: String? {
    let flags = (warnings ?? []).map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    if flags.contains("nap_ood_gated") { return "ood" }
    if flags.contains("blurry_image") { return "image_quality" }
    if let reason = abstention_reason?.trimmingCharacters(in: .whitespacesAndNewlines),
      !reason.isEmpty
    {
      return reason.lowercased()
    }
    if class_name == "not_a_plant" { return "not_a_plant" }
    return abstained == true || verdict_status?.lowercased() == "abstained" ? "unknown" : nil
  }
  var offline: Bool { warnings?.contains("offline_aqua") == true }
  var canAssign: Bool { reason == nil && !offline }
  var offersFrontier: Bool {
    let flags = warnings ?? []
    if offline || family == "frontier" || flags.contains("served_family:frontier") { return false }
    if let reason { return !["not_a_plant", "image_quality"].contains(reason) }
    return (confidence ?? 0) < 0.5 || (prediction_set?.classes?.count ?? 0) >= 2
      || flags.contains {
        ["low_confidence", "very_low_confidence", "uncertain_healthy"].contains($0)
          || $0.hasPrefix("disease_suspected:")
      }
  }

  func validated() throws -> Self {
    guard available != false else { throw APIError.unavailable }
    if reason == "image_quality" {
      guard ["", "unknown"].contains(class_name ?? ""), confidence ?? 0 == 0,
        all_probs?.isEmpty != false, top_k?.isEmpty != false
      else { throw APIError.invalid }
      return self
    }
    let tolerance: Float = 0.0011
    guard let key = class_name, let score = confidence, (0...1).contains(score),
      let name = disease_name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let probs = all_probs, Set(probs.keys) == Set(Self.labels),
      probs.values.allSatisfy({ (0...1).contains($0) }),
      abs(probs.values.reduce(0, +) - 1) <= 0.005,
      let probability = probs[key], abs(probability - score) <= tolerance,
      let best = probs.values.max(), best - probability <= tolerance,
      let top = top_k, top.first?.class == key
    else { throw APIError.invalid }
    var seen = Set<String>()
    var previous: Float = 1
    for candidate in top {
      guard let value = probs[candidate.class], seen.insert(candidate.class).inserted,
        (0...1).contains(candidate.confidence), abs(value - candidate.confidence) <= tolerance,
        candidate.confidence <= previous + tolerance
      else { throw APIError.invalid }
      previous = candidate.confidence
    }
    return self
  }
}

enum APIError: Error {
  /// `signInRequired`: the server answered 401, so the action needs a signed-in member.
  case unavailable, invalid, quota, signInRequired
  /// Any other refusal: the HTTP status and the server's error code when it sent one.
  case server(Int, String? = nil)
}
