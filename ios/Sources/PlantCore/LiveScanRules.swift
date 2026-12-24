import Foundation

// What the scan screen decides from an update (Android's `LiveScanRules`, the outlines of
// `LiveOverlayView` and the AR patience of `LiveScanWorker`).

/// What one analysed camera picture says.
struct LiveShot {
  /// Nil in AR until the plant has its anchor.
  var frame: LivePassFrame?
  /// The whole picture is too dark or too bright: `Guidance.lightingHint(image.exposure(...))`.
  var light: Hint?
  var walk: ArProgress?
}

extension UprightImage {
  /// Mean luma in 0...1 on a grid of every `step`th pixel, for the light of the whole picture.
  func exposure(step: Int = 16) -> Float {
    var (total, count) = (0, 0)
    for y in Swift.stride(from: 0, to: height, by: step) {
      for x in Swift.stride(from: 0, to: width, by: step) {
        total += QualityView.luma(base[y * stride + x])
        count += 1
      }
    }
    return Float(total / count) / 255
  }
}

extension Hint {
  /// The Android string of the advice.
  var text: String {
    switch self {
    case .moreLight: return "live_scan_dark"
    case .reduceGlare: return "live_scan_bright"
    case .closer: return "live_scan_closer"
    case .holdStill: return "live_scan_still"
    case .holdLeaf: return "live_scan_hold_leaf"
    case .fitLeaf: return "live_scan_fit_leaf"
    case .showUnderside: return "live_scan_under"
    case .showOlderLeaves: return "live_scan_older"
    case .showNewestLeaves: return "live_scan_newest"
    case .showUpper: return "live_scan_upper"
    case .showMiddle: return "live_scan_middle"
    case .showLower: return "live_scan_bottom"
    case .showLeft: return "live_scan_show_left"
    case .showRight: return "live_scan_show_right"
    case .moveAround: return "live_scan_around"
    case .showMore: return "live_scan_show_more"
    case .keepGoing: return "live_scan_continue"
    case .findLeaves: return "live_scan_find_leaves"
    }
  }
}

extension ArDirection {
  /// Nil when the walk has nothing to ask for: enough sides were seen.
  var text: String? {
    switch self {
    case .find: return "live_scan_find"
    case .tracking: return "live_scan_tracking"
    case .range: return "live_scan_range"
    case .left: return "live_scan_left"
    case .right: return "live_scan_right"
    case .higher: return "live_scan_higher"
    case .lower: return "live_scan_lower"
    case .covered: return nil
    }
  }
}

/// The one line of advice, as the name of its Android string. Light comes first, then the picture
/// of the leaves, and only then the way around the plant. A line stays long enough to be read,
/// unless the new one is about light.
struct HintLine {
  private var shown: String?
  private var since = 0

  mutating func next(_ now: Int, _ shot: LiveShot) -> String {
    let line = shot.light?.text ?? Self.line(shot)
    let light = line == Hint.moreLight.text || line == Hint.reduceGlare.text
    if let shown, line != shown, !light, now - since < LiveTuning.HINT_MS { return shown }
    if line != shown {
      shown = line
      since = now
    }
    return line
  }

  private static func line(_ shot: LiveShot) -> String {
    let walk = shot.walk?.direction.text
    guard let frame = shot.frame else { return walk ?? "live_scan_ready" }
    let moving = frame.hint == .keepGoing || frame.hint == .moveAround
    let enough = (frame.angles ?? 0) >= LiveTuning.AR_MIN_ANGLES && frame.hint == .keepGoing
    if let walk, moving, !enough { return walk }
    return frame.hint.text
  }
}

/// Offers the phone's light once the scan has asked for more light for a second, and keeps
/// offering it.
struct TorchOffer {
  static let waitMs = 1_000

  private var since: Int?
  private var offered = false

  mutating func update(_ now: Int, dark: Bool) -> Bool {
    since = dark ? since ?? now : nil
    if let since, now - since >= Self.waitMs { offered = true }
    return offered
  }
}

/// A pass outlives a call or a look at another app. After that the plant has to be scanned again.
struct PauseLimit {
  static let keepMs = 60_000

  private var since: Int?

  mutating func paused(_ now: Int) { since = now }

  /// False: the pause was too long.
  mutating func resumed(_ now: Int) -> Bool {
    defer { since = nil }
    return since.map { now - $0 < Self.keepMs } ?? true
  }
}

/// AR may take its time while there is no plant in view, but a plant in view needs its place
/// soon. `lost` turns true when the walk should go on with the ordinary camera.
struct ArPatience {
  static let limitMs = 12_000

  private var last: Int?
  private var waited = 0

  /// `posed`: the camera's place around the plant is known. `leaves`: some are in view.
  mutating func lost(_ now: Int, posed: Bool, tracking: Bool, anchored: Bool, leaves: Bool)
    -> Bool
  {
    let step = last.map { min(max(now - $0, 0), LiveTuning.MAX_STEP_MS) } ?? 0
    last = now
    if posed {
      waited = 0
    } else if !tracking || anchored || leaves {
      waited += step
    }
    return waited >= Self.limitMs
  }
}

/// The colour of an outline: white while looking, amber for a closer look, blue for the tapped
/// leaf. It never tells the health.
enum LeafTone {
  case looking, closer, chosen

  init(_ leaf: VisibleLeaf) {
    self = leaf.locked ? .chosen : leaf.flagged ? .closer : .looking
  }
}

enum LeafOutlines {
  static let limit = 8

  /// The leaves to outline: the tapped one, open questions, then those that have an outline
  /// already and the largest. Tapping and metering still use every leaf. A skipped one gets no
  /// outline: the scan does not wait for it.
  static func choose(_ leaves: [VisibleLeaf], drawn: Set<Int>) -> [VisibleLeaf] {
    let ranked = leaves.filter { $0.locked || !$0.skipped }.stablySorted { a, b in
      if a.locked != b.locked { return a.locked }
      if a.flagged != b.flagged { return a.flagged }
      if drawn.contains(a.id) != drawn.contains(b.id) { return drawn.contains(a.id) }
      return a.box.width * a.box.height > b.box.width * b.box.height
    }
    return Array(ranked.prefix(limit))
  }

  /// The leaf a tap at a normalized place chooses: the smallest one there. A second tap on the
  /// chosen leaf, or a tap beside every leaf, chooses none.
  static func tapped(_ x: Float, _ y: Float, _ leaves: [VisibleLeaf], chosen: Int?) -> Int? {
    let hits = leaves.filter {
      $0.box.left <= x && x < $0.box.right && $0.box.top <= y && y < $0.box.bottom
    }
    if hits.contains(where: { $0.id == chosen }) { return nil }
    return hits.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }?.id
  }
}

/// Moves the outlines from where they are now to the newest boxes. A leaf that just appeared does
/// not travel.
struct OutlineEase {
  static let easeMs = 120

  private var from = [Int: Box]()
  private var to = [Int: Box]()
  private var since = 0

  mutating func move(_ now: Int, _ leaves: [VisibleLeaf], animate: Bool) {
    var start = [Int: Box]()
    if animate { for leaf in leaves { start[leaf.id] = at(now, leaf.id) } }
    from = start
    to = Dictionary(leaves.map { ($0.id, $0.box) }) { $1 }
    since = now
  }

  func moving(_ now: Int) -> Bool { !from.isEmpty && now - since < Self.easeMs }

  func at(_ now: Int, _ id: Int) -> Box? {
    guard let end = to[id], let start = from[id] else { return to[id] }
    let rest = 1 - min(max(Float(now - since) / Float(Self.easeMs), 0), 1)
    let left = rest * rest
    func mix(_ a: Float, _ b: Float) -> Float { b + (a - b) * left }
    return Box(
      left: mix(start.left, end.left), top: mix(start.top, end.top),
      right: mix(start.right, end.right), bottom: mix(start.bottom, end.bottom))
  }
}

/// What a new user is told, and how often.
struct LiveIntro {
  static let privacyScans = 3
  private static let seenKey = "liveScanIntroSeen"
  private static let scansKey = "liveScanCount"

  private let defaults: UserDefaults

  init(_ defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var seen: Bool {
    get { defaults.bool(forKey: Self.seenKey) }
    nonmutating set { defaults.set(newValue, forKey: Self.seenKey) }
  }

  /// The line about the photos is on the screen for the first scans. Later it is behind the title.
  var showsPrivacy: Bool { defaults.integer(forKey: Self.scansKey) < Self.privacyScans }

  func scanned() {
    if showsPrivacy {
      defaults.set(defaults.integer(forKey: Self.scansKey) + 1, forKey: Self.scansKey)
    }
  }
}
