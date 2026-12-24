import Foundation

// What a look is worth and what the screen asks for next (Android's `Quality` and `Guidance`).

/// The blur gate's numbers, the same as the server's (Android's `util/BlurGate`).
enum BlurGate {
  static let varianceFloor = 50.0
  /// Long side after downscaling.
  static let maxSide = 320
}

/// Crop dimensions before resizing, Laplacian variance at the blur gate's scale and mean luma in
/// 0...1.
struct Quality: Equatable {
  var cropShortSidePx: Int
  var blurVariance: Double
  var exposure: Float

  var tooSmall: Bool { cropShortSidePx < LiveTuning.PHOTO_MIN_SIDE }

  var problem: Hint? {
    if let light = Guidance.lightingHint(exposure) { return light }
    if tooSmall { return .closer }
    if !blurVariance.isFinite || blurVariance < BlurGate.varianceFloor { return .holdStill }
    return nil
  }

  var usable: Bool { problem == nil }

  /// The weight of this look among a leaf's votes.
  var weight: Float { score(LiveTuning.VOTE_GOOD_SIDE) }

  /// The same for the photo to send, where more pixels help for longer.
  var photoRank: Float { score(LiveTuning.PHOTO_GOOD_SIDE) }

  /// Saturate the quality factors so one unusually high-contrast frame cannot dominate.
  private func score(_ goodSide: Int) -> Float {
    if !usable { return 0 }
    let size = min(Float(cropShortSidePx) / Float(goodSide), 1)
    let focus = min((blurVariance / (4 * BlurGate.varianceFloor)).squareRoot(), 1)
    let light = 1 - abs(exposure - 0.5)
    return size * Float(focus) * light
  }
}

/// The raw values are Android's names, as the shared test cases write them.
enum Hint: String, CaseIterable {
  case findLeaves = "FIND_LEAVES"
  case closer = "CLOSER"
  case holdStill = "HOLD_STILL"
  case holdLeaf = "HOLD_LEAF"
  case fitLeaf = "FIT_LEAF"
  case moreLight = "MORE_LIGHT"
  case reduceGlare = "REDUCE_GLARE"
  case keepGoing = "KEEP_GOING"
  case showUnderside = "SHOW_UNDERSIDE"
  case showOlderLeaves = "SHOW_OLDER_LEAVES"
  case showNewestLeaves = "SHOW_NEWEST_LEAVES"
  case showUpper = "SHOW_UPPER"
  case showMiddle = "SHOW_MIDDLE"
  case showLower = "SHOW_LOWER"
  case showLeft = "SHOW_LEFT"
  case showRight = "SHOW_RIGHT"
  case moveAround = "MOVE_AROUND"
  case showMore = "SHOW_MORE"

  var aboutLight: Bool { self == .moreLight || self == .reduceGlare }
}

enum Guidance {
  /// Mean luma normalized to 0...1. Available even before finding the first leaf.
  static func lightingHint(_ exposure: Float) -> Hint? {
    if !exposure.isFinite || exposure < 45 / 255 { return .moreLight }
    return exposure > 225 / 255 ? .reduceGlare : nil
  }

  static func hint(
    _ leafCount: Int, _ quality: Quality? = nil, _ verdict: LeafVerdict? = nil,
    sinceFirstViewMs: Int = 0
  ) -> Hint {
    let problem = quality?.problem
    if let problem, problem.aboutLight { return problem }
    if leafCount <= 0 { return .findLeaves }
    if let problem { return problem }
    guard let verdict, verdict.state == .unsure, !verdict.finished else { return .keepGoing }

    // Equal ones in the order of the classes, which is the alphabet.
    let top = verdict.probabilities
      .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
      .prefix(2).map(\.key)
    if top.contains("pests") { return .showUnderside }
    if top.contains("leaf_scorch_underwatering") && top.contains("nutrient_deficiency") {
      return .showOlderLeaves
    }
    if top.contains("viral_disease") { return .showNewestLeaves }
    return verdict.independentViews == 1 && sinceFirstViewMs < 1_200 ? .holdLeaf : .keepGoing
  }

  /// Leaves lead. In AR the walk around the plant can hold the ring back. An open question keeps
  /// it below full.
  static func progress(finishedLeaves: Int, target: Int, angles: Int?, covered: Bool) -> Float {
    if target <= 0 { return 0 }
    let leaves = min(max(Float(finishedLeaves) / Float(target), 0), 1)
    let walk = angles.map { min(max(Float($0) / Float(LiveTuning.AR_MIN_ANGLES), 0), 1) } ?? 1
    return min(leaves, walk, covered ? 1 : 0.99)
  }
}

/// Shows one hint long enough to read it. A new one about light does not wait.
struct HintPace {
  private var shown: Hint?
  private var since = 0

  mutating func next(_ hint: Hint, _ now: Int) -> Hint {
    if let shown, hint == shown || (!hint.aboutLight && now - since < LiveTuning.HINT_MS) {
      return shown
    }
    shown = hint
    since = now
    return hint
  }
}
