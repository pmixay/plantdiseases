import Foundation

// What the answers of one live scan say, about each leaf and about the plant. The rules are
// Android's `LiveConfirmationPolicy`, `LiveResultModel` and `LiveResultData`.

/// Whether a server answer about a whole photo is about one leaf in it. The server judges the
/// photo, with Gamma or Frontier: a good diagnosis of another leaf must never confirm this one.
/// `box` is the leaf's upright box, normalized to the submitted photo.
extension Diagnosis {
  /// A clear answer for this leaf: one class, no warning and enough confidence.
  func canConfirmLeaf(_ box: Box) -> Bool {
    describesLeaf(box) && (confidence ?? 0) >= LiveLeafRow.clearConfidence
      && warnings?.isEmpty != false
      && (prediction_set == nil || prediction_set?.classes == class_name.map { [$0] })
      && detection?.is_diseased == (is_healthy != true)
  }

  /// An accepted answer about this leaf, also when it is weak or has alternatives. The result
  /// page shows it as uncertain, as a photo scan does. It never confirms a leaf.
  func describesLeaf(_ box: Box) -> Bool {
    isAcceptedAnswer && detection?.matches(box) == true
  }

  /// An accepted answer about the photo. Whether it is about the target leaf is a separate
  /// question.
  var isAcceptedAnswer: Bool {
    guard let family, ["gamma", "frontier"].contains(family) else { return false }
    return available != false && requested_family == family && family_fallback_reason == nil
      && verdict_status == "accepted" && reason == nil && (try? validated()) != nil
      && (is_healthy == true) == (class_name == "healthy")
  }
}

extension Diagnosis.Detection {
  /// Above this share of the photo, the target leaf is the photo's subject. A leaf crop has
  /// about 0.7.
  private static let leafPhotoShare: Float = 0.6

  fileprivate func matches(_ target: Box) -> Bool {
    guard target.valid, let image_width, let image_height, (1...1024).contains(image_width),
      (1...1024).contains(image_height)
    else { return false }
    let leafPhoto = target.width * target.height >= Self.leafPhotoShare
    let regions = regions ?? []
    // The detector may find no separate leaf in a close crop. The server then judges the whole
    // crop.
    guard let region = primary_region else { return leafPhoto && regions.isEmpty }
    guard regions.contains(region) else { return false }
    let width = Float(image_width)
    let height = Float(image_height)
    let detected = Box(
      left: Float(region.x) / width, top: Float(region.y) / height,
      right: (Float(region.x) + Float(region.width)) / width,
      bottom: (Float(region.y) + Float(region.height)) / height)
    guard detected.valid else { return false }
    // Edges of neighbours in a leaf crop have little area in the server's vote. The highlighted
    // region must still lie on the target.
    if leafPhoto { return detected.shareInside(target) >= 0.5 }
    // In a wide frame the server's vote covers every leaf, so only a lone region can be this
    // leaf.
    return regions.count == 1 && detected.iou(target) >= 0.5
  }
}

extension Box {
  fileprivate func shareInside(_ other: Box) -> Float {
    let across = min(right, other.right) - max(left, other.left)
    let down = min(bottom, other.bottom) - max(top, other.top)
    return max(0, across) * max(0, down) / (width * height)
  }
}

/// Why a leaf has no answer, or why its answer is uncertain.
enum LiveDoubt: Equatable {
  case missing, abstained, warning, rejected, lowConfidence, ambiguous
  /// Two photos of the leaf name different classes.
  case disagree
  case unconfirmed
}

/// One leaf on the result page. A response accepted by the review supplies a `certain` answer. A
/// weak or ambiguous one about the same leaf is still shown, marked uncertain, as on a photo
/// scan. A second photo may back a clear answer. Two photos that name different classes leave
/// the leaf uncertain, and two weak answers never add up to a certain one.
struct LiveLeafRow: Identifiable {
  static let clearConfidence: Float = 0.75

  /// What one photo of a leaf says about that leaf.
  private struct Photo {
    let response: Diagnosis?
    let box: Box
    let certain: Bool
    let answer: Diagnosis?

    init(_ response: Diagnosis?, confirmed: Bool, box: Box) {
      let clear = response?.canConfirmLeaf(box) == true
      self.response = response
      self.box = box
      certain = clear && confirmed
      answer = certain || (!clear && response?.describesLeaf(box) == true) ? response : nil
    }

    var confidence: Float { answer?.confidence ?? 0 }

    var doubt: LiveDoubt {
      guard let response, response.available != false else { return .missing }
      if response.reason != nil { return .abstained }
      // The photo has a usable answer, but not for this leaf. Its warnings may be about a
      // neighbour.
      if answer == nil && response.isAcceptedAnswer { return .unconfirmed }
      if response.warnings?.isEmpty == false { return .warning }
      if response.verdict_status != "accepted" { return .rejected }
      if (response.confidence ?? 0) < LiveLeafRow.clearConfidence { return .lowConfidence }
      if (response.prediction_set?.classes?.count ?? 0) > 1 { return .ambiguous }
      return .unconfirmed
    }
  }

  let id: Int
  /// 0 upper, 1 middle, 2 lower part of the plant. Nil when unknown.
  let band: Int?
  /// The photo that `answer` and `box` belong to: 0 the leaf's own photo, 1 its second view.
  let view: Int
  let box: Box
  let certain: Bool
  /// What the leaf's own page shows.
  let answer: Diagnosis?
  /// No photo of this leaf has a usable answer yet, and one is still on its way.
  let waiting: Bool
  /// `gamma` or `frontier`: which model answered.
  let family: String?
  /// The abstention reason of the shown photo (`Diagnosis.reason`).
  let abstention: String?
  let warnings: [String]
  /// Classes the server could not rule out.
  let possible: [String]
  /// The answer that counts for the plant in `LiveVerdict`, certain or not. It differs from
  /// `answer` when the photos disagree and the more confident one is healthy: the other one
  /// names a disease, and that must reach the plant's result.
  let vote: Diagnosis?
  let reason: LiveDoubt?

  var confidence: Float? { answer.map { $0.confidence ?? 0 } }
  var showsSuspected: Bool { answer?.is_healthy == true }

  /// The class of `vote`.
  var state: LeafState {
    guard let vote else { return .unsure }
    return vote.is_healthy == true ? .healthy : .diseased
  }

  /// The colour of the leaf. Only a certain answer earns green or red.
  var outline: LeafState { certain ? state : .unsure }

  /// `pending`: a photo of this leaf is still being checked.
  init(_ leaf: LiveScanLeaf, pending: Bool = false) {
    var photos = [Photo(leaf.response, confirmed: leaf.confirmed, box: leaf.box)]
    if let second = leaf.second {
      photos.append(Photo(second.response, confirmed: second.confirmed, box: second.box))
    }
    let answered = photos.indices.filter { photos[$0].answer != nil }
    let disagree = Set(answered.map { photos[$0].answer?.class_name }).count > 1
    let shown =
      answered.max { a, b in
        // Between two photos of one class a certain answer leads. Between two classes only the
        // confidence says which one the page shows.
        if !disagree && photos[a].certain != photos[b].certain { return photos[b].certain }
        return photos[a].confidence < photos[b].confidence
      } ?? 0
    let photo = photos[shown]

    id = leaf.id
    band = leaf.band
    view = shown
    box = photo.box
    certain = photo.certain && !disagree
    answer = photo.answer
    waiting = pending && photo.answer == nil
    family = photo.response?.family.flatMap { ["gamma", "frontier"].contains($0) ? $0 : nil }
    abstention = photo.response?.reason
    warnings = photo.response?.warnings ?? []
    var classes = [String]()
    for item in disagree ? answered.map({ photos[$0] }) : [photo] {
      if disagree, let key = item.answer?.class_name { classes.append(key) }
      classes += item.response?.prediction_set?.classes ?? []
    }
    possible = classes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    let sick = answered.filter { disagree && photos[$0].answer?.is_healthy != true }
      .max { photos[$0].confidence < photos[$1].confidence }
    vote = sick.flatMap { photos[$0].answer } ?? photo.answer
    if certain || waiting {
      reason = nil
    } else {
      reason = disagree ? .disagree : photo.doubt
    }
  }
}

/// One disease named on the plant.
struct LiveFinding: Equatable {
  let key: String
  let count: Int
  let meanConfidence: Double
  let bestLeafID: Int
  /// At least one leaf has a clear answer for this class.
  let certain: Bool
}

/// The plant's result (Android's `combineLiveVerdict`). One vote per submitted leaf; exact ties
/// keep the submission order. A clear disease always leads. An uncertain one leads only when
/// healthy leaves do not outweigh the rest. Two photos that name different classes include a
/// disease, so a plant with such a leaf is never healthy for certain.
struct LiveVerdict {
  let checked: Int
  let healthy: Int
  let unresolved: Int
  let diseases: [LiveFinding]
  /// The `vote` of the leading leaf.
  let main: Diagnosis?
  /// `main` rests on weak or ambiguous answers only, or says healthy although two photos of a
  /// leaf disagree.
  let uncertain: Bool
  var accepted: Int { checked - unresolved }

  init(_ rows: [LiveLeafRow]) {
    let healthyRows = rows.filter { $0.state == .healthy }
    var order = [String]()
    var groups = [String: [LiveLeafRow]]()
    for row in rows where row.state == .diseased {
      let key = row.vote?.class_name ?? ""
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append(row)
    }
    let found = order.enumerated().map { index, key -> (index: Int, finding: LiveFinding) in
      let leaves = groups[key] ?? []
      let sum = leaves.reduce(0.0) { $0 + Double($1.vote?.confidence ?? 0) }
      return (
        index,
        LiveFinding(
          key: key, count: leaves.count, meanConfidence: sum / Double(leaves.count),
          bestLeafID: Self.strongest(leaves)?.id ?? 0, certain: leaves.contains(where: \.certain))
      )
    }.sorted { a, b in
      if a.finding.certain != b.finding.certain { return a.finding.certain }
      if a.finding.count != b.finding.count { return a.finding.count > b.finding.count }
      if a.finding.meanConfidence != b.finding.meanConfidence {
        return a.finding.meanConfidence > b.finding.meanConfidence
      }
      return a.index < b.index
    }.map(\.finding)
    let affected = found.reduce(0) { $0 + $1.count }
    let mostlyHealthy =
      !healthyRows.isEmpty && healthyRows.count >= rows.count - healthyRows.count
      && (healthyRows.contains(where: \.certain) || healthyRows.count > affected)
    var leader: LiveLeafRow?
    if let first = found.first, first.certain || !mostlyHealthy {
      leader = rows.first { $0.id == first.bestLeafID }
    } else if mostlyHealthy {
      leader = Self.strongest(healthyRows)
    }
    checked = rows.count
    healthy = healthyRows.count
    unresolved = rows.filter { $0.answer == nil }.count
    diseases = found
    main = leader?.vote
    let doubted = leader?.state == .healthy && rows.contains { $0.reason == .disagree }
    uncertain = leader.map { !$0.certain || doubted } ?? false
  }

  private static func strongest(_ rows: [LiveLeafRow]) -> LiveLeafRow? {
    rows.max { a, b in
      a.certain != b.certain
        ? b.certain : (a.vote?.confidence ?? 0) < (b.vote?.confidence ?? 0)
    }
  }
}

/// The part of the plant with at least three quarters of the affected leaves, or nil: 0 upper,
/// 1 middle, 2 lower. Healthy or sick, some checked leaf must sit elsewhere: a scan of the lower
/// leaves alone cannot say that the damage is mostly there. Counts certain answers only.
enum LiveBand {
  /// Fewer affected leaves than this say nothing about where the damage sits.
  static let fewestLeaves = 3

  static func affected(_ rows: [LiveLeafRow]) -> Int? {
    let checked = rows.filter(\.certain)
    let sick = checked.filter { $0.state == .diseased }
    guard sick.count >= fewestLeaves else { return nil }
    let counts = Dictionary(grouping: sick.compactMap(\.band)) { $0 }.mapValues(\.count)
    guard let (band, count) = counts.first(where: { $0.value * 4 >= sick.count * 3 }),
      count > 0, checked.contains(where: { $0.band != nil && $0.band != band })
    else { return nil }
    return band
  }
}

/// Reads one JPEG, off the main thread for a saved scan. Nil when the photo is gone.
typealias LivePhoto = () -> Data?

struct LiveSpecies: Codable, Equatable {
  var scientific: String?
  var common: String?
}

/// Everything the result pages show, from the pass still in memory or from a saved scan.
struct LiveResultData {
  let leaves: [LiveScanLeaf]
  let photos: [LivePhoto]
  /// The second photo of each leaf, or nil for a leaf with one photo.
  let secondPhotos: [LivePhoto?]
  /// Every photo has been checked. Until then the page shows progress and no plant verdict.
  let complete: Bool
  let species: LiveSpecies?
  let rows: [LiveLeafRow]
  let combined: LiveVerdict
  /// Where most of the damage sits (`LiveBand`). Nil when nothing can be said.
  let band: Int?

  /// `pending`: leaves with a photo that is still being checked.
  init(
    leaves: [LiveScanLeaf], photos: [LivePhoto], secondPhotos: [LivePhoto?] = [],
    pending: Set<Int> = [], complete: Bool = true, species: LiveSpecies? = nil
  ) {
    self.leaves = leaves
    self.photos = photos
    self.secondPhotos = secondPhotos
    self.complete = complete
    self.species = species
    rows = leaves.map { LiveLeafRow($0, pending: pending.contains($0.id)) }
    combined = LiveVerdict(rows)
    band = complete ? LiveBand.affected(rows) : nil
  }

  /// Leaves that are no longer waiting, out of `leaves`.
  var answered: Int { rows.filter { !$0.waiting }.count }

  /// The photo that the answer and box of the row at `index` belong to.
  func photo(_ index: Int) -> LivePhoto {
    if rows[index].view > 0, secondPhotos.indices.contains(index),
      let second = secondPhotos[index]
    {
      return second
    }
    return photos[index]
  }
}

/// Leaves with a certain disease answer, out of the `clear` ones: those with any certain
/// answer. The `unclear` rest may be sick too, so a page that shows the counts names them as
/// well.
struct LiveLeafShare: Equatable {
  let affected: Int
  let clear: Int
  let unclear: Int

  /// Nil when most leaves are unclear: a difference could be in the photos alone.
  init?(_ rows: [LiveLeafRow]) {
    let certain = rows.filter(\.certain)
    unclear = rows.count - certain.count
    guard !certain.isEmpty, certain.count >= unclear else { return nil }
    affected = certain.filter { $0.state == .diseased }.count
    clear = certain.count
  }
}

/// Two scans of one plant side by side. They may have looked at different leaves, so this
/// supports a statement about the two counts and none about a single leaf.
struct LiveComparison: Equatable {
  let now: LiveLeafShare
  let before: LiveLeafShare
  let beforeDate: Date

  init?(_ rows: [LiveLeafRow], previous: LiveScan) {
    guard let now = LiveLeafShare(rows),
      let before = LiveLeafShare(previous.record.leaves.map { LiveLeafRow($0) })
    else { return nil }
    self.now = now
    self.before = before
    beforeDate = previous.card.date
  }
}
