import Foundation

extension Diagnosis {
  /// The warnings, trimmed and lower case, as the app compares them.
  var flags: [String] {
    (warnings ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
  }
  /// The score as a whole percent. Truncated, as Android shows it.
  var percent: Int {
    let value = confidence ?? 0
    guard value.isFinite else { return 0 }
    return Int(max(0, min(1, value)) * 100)
  }
  /// An accepted healthy verdict. A rejected healthy argmax is no verdict.
  var isHealthyVerdict: Bool {
    reason == nil && (is_healthy ?? (class_name == "healthy"))
  }
}

/// What the result screen shows for one diagnosis: which of the states and warnings the
/// Android result screen distinguishes applies, and which actions and sections are offered.
/// The views only render this.
struct ResultState: Equatable {
  /// The verdict header. `uncertainHealthy` is a healthy verdict the server hedged
  /// (`uncertain_healthy`): the name stays healthy, the header says the model is not sure.
  enum Status: Equatable { case healthy, uncertainHealthy, disease, notAPlant, inconclusive }
  /// The colour family of the header: green, amber for a hedged healthy verdict, red, or the
  /// neutral blue of a rejection.
  enum Tone: Equatable { case good, caution, bad, neutral }
  /// An uncertain score. The retake advice sits inside the verdict card.
  enum Advisory: Equatable { case low, veryLow }
  /// The one pipeline warning worth a card of its own, by Android's priority: offline, blur,
  /// not a leaf, a suspected disease (behind a weak healthy verdict, then behind a confident
  /// one), uncertain healthy, the viral variegation caveat.
  enum Notice: Equatable {
    case offline, blurry, ood, uncertainSuspected(String), suspected(String), uncertainHealthy
    case viralVariegation
  }
  enum FeedbackKind: Equatable {
    case none
    /// "Was this right?" with a yes and a no.
    case confirm
    /// A rejection: the single action "this is a plant".
    case isAPlant
  }
  struct Alternative: Equatable {
    let key: String
    let probability: Float
    var percent: Int { Int(max(0, min(1, probability)) * 100) }
  }

  /// Android falls back to these when an older response has no warning flag.
  static let lowConfidenceFloor: Float = 0.5
  static let veryLowConfidenceFloor: Float = 0.4

  let status: Status
  let tone: Tone
  let reason: String?
  /// A rejection: not a plant, a blurry photo, out of distribution or unknown.
  let rejected: Bool
  let offline: Bool
  let showsConfidence: Bool
  let advisory: Advisory?
  let notice: Notice?
  /// The top three probabilities, the verdict first. Empty or one row when there is nothing
  /// to compare.
  let alternatives: [Alternative]
  /// The classes of the advisory conformal set, when it holds two or more.
  let undecided: [String]
  let offersFrontier: Bool
  /// An offline result can be rechecked with the online model.
  let offersImprove: Bool
  let canAssign: Bool
  let showsCare: Bool
  let showsSpecies: Bool
  let showsDoctor: Bool
  let showsShare: Bool
  /// The symptom questionnaire is offered when the photo could not settle it.
  let showsSymptomChecker: Bool
  /// The guide page of the verdict class, when there is one.
  let guideKey: String?
  let feedback: FeedbackKind

  init(_ d: Diagnosis) {
    let reason = d.reason
    let rejected = reason != nil
    let offline = d.offline
    let healthy = d.isHealthyVerdict
    self.reason = reason
    self.rejected = rejected
    self.offline = offline
    if reason == "not_a_plant" {
      status = .notAPlant
    } else if rejected {
      status = .inconclusive
    } else if !healthy {
      status = .disease
    } else {
      status = d.flags.contains("uncertain_healthy") ? .uncertainHealthy : .healthy
    }
    switch status {
    case .healthy: tone = .good
    case .uncertainHealthy: tone = .caution
    case .disease: tone = .bad
    case .notAPlant, .inconclusive: tone = .neutral
    }
    showsConfidence = !rejected
    advisory = rejected ? nil : Self.advisory(d)
    notice = rejected ? nil : Self.notice(d)
    let rows = Self.alternatives(d)
    alternatives = rejected ? [] : rows
    let set = d.prediction_set?.classes ?? []
    undecided = !rejected && set.count >= 2 ? set : []
    offersFrontier = d.offersFrontier
    offersImprove = offline
    canAssign = d.canAssign
    showsCare = !rejected
    showsSpecies = !rejected && Self.speciesName(d) != nil
    showsDoctor = !rejected
    showsShare = !rejected
    showsSymptomChecker = rejected || ((d.confidence ?? 0) < Self.lowConfidenceFloor && !healthy)
    guideKey = rejected ? nil : GuideTopics.topic(forClass: d.class_name)?.id
    if d.feedback_receipt == nil || offline {
      feedback = .none
    } else {
      feedback = rejected ? .isAPlant : .confirm
    }
  }

  /// Server flags first; numeric floors for scans saved by older builds. Very low wins.
  static func advisory(_ d: Diagnosis) -> Advisory? {
    let flags = d.flags
    let score = d.confidence ?? 0
    if flags.contains("very_low_confidence") || score < veryLowConfidenceFloor { return .veryLow }
    if flags.contains("low_confidence") || score < lowConfidenceFloor { return .low }
    return nil
  }

  static func notice(_ d: Diagnosis) -> Notice? {
    let flags = d.flags
    if flags.contains("offline_aqua") { return .offline }
    if flags.contains("blurry_image") { return .blurry }
    if flags.contains("nap_ood_gated") { return .ood }
    if let flag = flags.first(where: { $0.hasPrefix("disease_suspected:") }) {
      let key = String(flag.dropFirst("disease_suspected:".count))
      // The server flags a healthy top-1 under its floor as low confidence: the plant then
      // does not "look mostly healthy".
      let weak = flags.contains("low_confidence") || flags.contains("very_low_confidence")
      return weak ? .uncertainSuspected(key) : .suspected(key)
    }
    if flags.contains("uncertain_healthy") { return .uncertainHealthy }
    if flags.contains("viral_variegation_caveat") { return .viralVariegation }
    return nil
  }

  static func alternatives(_ d: Diagnosis) -> [Alternative] {
    var rows = [(key: String, value: Float)]()
    if let probs = d.all_probs, !probs.isEmpty {
      rows = probs.map { (key: $0.key, value: $0.value) }
    } else {
      rows = (d.top_k ?? []).map { (key: $0.class, value: $0.confidence) }
    }
    rows.sort { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
    var result = [Alternative]()
    for (index, row) in rows.prefix(3).enumerated() where index == 0 || row.value >= 0.005 {
      result.append(Alternative(key: row.key, probability: row.value))
    }
    return result
  }

  /// The scientific name of the detected species, when PlantNet found one.
  static func speciesName(_ d: Diagnosis) -> String? {
    let name = d.species?.best?.scientific_name?.trimmingCharacters(in: .whitespacesAndNewlines)
    return name?.isEmpty == false ? name : nil
  }
}
