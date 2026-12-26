import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// The rules behind the scanner, the crop editor, the analysis screen and the light meter,
// ported from Android's ui/camera (CameraFragment, ModelSelector, LightMeterActivity),
// ui/crop/CropImageView and ui/analysis/AnalysisActivity. The screens show the Android
// resource names these return.

/// Which model a new scan runs on, and when the scanner refuses a photo it cannot send
/// anywhere (CameraFragment.effectiveFamily, refuseOffline, applyOfflineScanState).
enum ScannerModelChoice {
  /// ModelSelector.forScan: offline with Aqua installed runs on the phone; everything else
  /// runs the default server model, which keeps its own fallback to Aqua.
  static func runsOnPhone(online: Bool, aquaInstalled: Bool) -> Bool {
    !online && aquaInstalled
  }

  /// The toast of a shutter or gallery tap that has nowhere to go, or nil when the photo can
  /// be taken. Species identification is always server side.
  static func offlineRefusal(online: Bool, identify: Bool, aquaInstalled: Bool) -> String? {
    if online { return nil }
    if identify { return "offline_action_unavailable" }
    return aquaInstalled ? nil : "offline_scan_needs_model"
  }

  /// The offline strip over the camera: a limited scan still works, or scanning is off.
  static func offlineNotice(aquaInstalled: Bool) -> String {
    aquaInstalled ? "offline_notice_scan_on_device" : "offline_notice_scan_unavailable"
  }

  /// The zoom pill: `String.format(Locale.US, "%.1fx", ratio)`.
  static func zoomLabel(_ ratio: Double) -> String {
    let tenths = Int((ratio * 10).rounded())
    return "\(tenths / 10).\(tenths % 10)x"
  }

  /// Seconds between two accepted shutter taps (`captureDebounceMs`).
  static let shutterDebounce: TimeInterval = 0.8
}

/// A photo the phone could not decode before it was sent (ImageUtils.ImageDecodeException).
struct AnalysisImageUnreadable: Error {}

/// The error panel of the analysis screen: which Android title and detail a failure shows
/// (AnalysisActivity.startAnalysis). A used-up allowance is `metered`: the screen shows the
/// limit's own wording and the app-wide limit dialog.
enum AnalysisFailure: Equatable {
  case unreadableImage
  case timeout
  case noNetwork
  case busy
  case metered
  case starting
  case modelUnavailable
  case unsupportedImage
  case untrusted
  case other

  static func of(_ error: Error) -> AnalysisFailure {
    if error is AnalysisImageUnreadable { return .unreadableImage }
    if let url = error as? URLError {
      return url.code == .timedOut ? .timeout : .noNetwork
    }
    if error is DecodingError { return .untrusted }
    guard let api = error as? APIError else { return .other }
    switch api {
    case .quota, .server(402, _): return .metered
    case .server(429, _), .server(403, _): return .busy
    case .server(503, _): return .starting
    case .server(400, _), .server(413, _), .server(415, _): return .unsupportedImage
    case .unavailable: return .modelUnavailable
    case .invalid: return .untrusted
    default: return .other
    }
  }

  /// The Android string names of the title and the detail. `metered` has none: its text comes
  /// from the limit's own copy.
  var resources: (title: String, detail: String)? {
    switch self {
    case .unreadableImage: return ("image_decode_error_title", "image_decode_error_detail")
    case .timeout: return ("server_not_responding", "server_not_responding_detail")
    case .noNetwork: return ("no_network", "no_network_detail")
    case .busy: return ("server_busy", "server_busy_detail")
    case .metered: return nil
    case .starting: return ("server_starting", "server_starting_detail")
    case .modelUnavailable: return ("model_unavailable_title", "model_unavailable_detail")
    case .unsupportedImage: return ("unsupported_image_title", "unsupported_image_detail")
    case .untrusted: return ("analysis_contract_error_title", "analysis_contract_error_detail")
    case .other: return ("analysis_error", "unknown_error")
    }
  }
}

/// The answer of species identification as the panel of the identify screen shows it
/// (SpeciesIdentifyActivity.runIdentify): one species for the card, or a status line.
enum SpeciesIdentifyAnswer: Equatable {
  /// The best match with a scientific name, and its common name when there is one.
  case species(scientific: String, common: String?)
  /// A status line: the Android string name.
  case status(String)

  static func of(_ reply: SpeciesIdentification) -> SpeciesIdentifyAnswer {
    if reply.source == "skipped_nap" { return .status("identify_not_a_plant") }
    if reply.available == false {
      switch reply.source {
      case "budget_exhausted": return .status("identify_shared_budget_exhausted")
      case "budget_unavailable": return .status("identify_shared_budget_unavailable")
      default: return .status("identify_unavailable")
      }
    }
    let named = (reply.results ?? []).filter {
      !($0.scientific_name ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }
    guard let top = named.max(by: { ($0.score ?? 0) < ($1.score ?? 0) }),
      let scientific = top.scientific_name
    else { return .status("identify_no_match") }
    let common = top.common_names?.first?.trimmingCharacters(in: .whitespaces)
    return .species(scientific: scientific, common: (common?.isEmpty ?? true) ? nil : common)
  }
}

/// The light meter's gauge and verdicts (LightMeterActivity), for the five plant types in
/// `WateringType`'s order (Android's PlantTypes).
enum LightMeterMath {
  /// The right end of the gauge: above it is outdoor sun.
  static let maxLux: Double = 30_000
  /// Exponential smoothing of the live reading.
  static let smoothing: Double = 0.1
  /// The labelled ticks under the gauge.
  static let ticks: [Int] = [1, 10, 100, 1_000, 10_000, 30_000]

  /// The ideal band of each plant type, in lux.
  static func range(_ type: WateringType) -> ClosedRange<Int> {
    switch type {
    case .general: return 1000...5000
    case .succulent: return 5000...15000
    case .tropical: return 500...3000
    case .fern: return 200...1000
    case .vegetable: return 5000...10000
    }
  }

  /// The plant type from a scientific name, then a common name, else general.
  static func type(scientific: String?, common: String?) -> WateringType {
    let first = WateringType.from(scientificName: scientific ?? "")
    if first != .general { return first }
    let fallback = (common ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return fallback.isEmpty ? .general : WateringType.from(scientificName: fallback)
  }

  /// The gauge position in 0...1 on a log scale: ln(1 + lux) / ln(1 + 30000).
  static func fraction(_ lux: Double) -> Double {
    let clamped = min(maxLux, max(0, lux))
    return min(1, max(0, log(1 + clamped) / log(1 + maxLux)))
  }

  /// The tick label: 1000 and more in thousands ("10k").
  static func tickLabel(_ lux: Int) -> String { lux >= 1000 ? "\(lux / 1000)k" : "\(lux)" }

  enum Verdict: Equatable { case dark, ideal, bright }

  /// Below the band is too dark, inside it is good, above it too bright.
  static func verdict(_ lux: Double, _ type: WateringType) -> Verdict {
    let band = range(type)
    if lux < Double(band.lowerBound) { return .dark }
    if lux <= Double(band.upperBound) { return .ideal }
    return .bright
  }

  /// The reading after one more sample: the first sample is taken as it is.
  static func smoothed(previous: Double, sample: Double) -> Double {
    previous == 0 ? sample : smoothing * sample + (1 - smoothing) * previous
  }

  /// The big number: grouped by thousands above 999 ("1,240", in Russian "1 240").
  static func luxText(_ lux: Double, russian: Bool) -> String {
    let value = max(0, Int(lux))
    let digits = String(value)
    guard value > 999 else { return digits }
    let separator = russian ? "\u{00A0}" : ","
    var out = ""
    for (index, character) in digits.enumerated() {
      if index > 0 && (digits.count - index) % 3 == 0 { out += separator }
      out.append(character)
    }
    return out
  }

  /// Illuminance in lux from the camera's automatic exposure. With the exposure settled on a
  /// mid-grey scene, the incident-light meter equation E = C * N^2 / (t * S) holds, with C
  /// about 250 for a flat sensor. `offset` is how far the picture is from that settled
  /// exposure, in stops (positive: brighter than the exposure aims for).
  static func lux(aperture: Double, exposureSeconds: Double, iso: Double, offset: Double = 0)
    -> Double
  {
    guard aperture > 0, exposureSeconds > 0, iso > 0 else { return 0 }
    let settled = 250 * aperture * aperture / (exposureSeconds * iso)
    let corrected = settled * pow(2, max(-4, min(4, offset)))
    return min(200_000, max(0, corrected))
  }
}

/// A crop rectangle in points, inside the photo's frame on screen.
struct CropFrame: Equatable {
  var left: Double
  var top: Double
  var right: Double
  var bottom: Double

  var width: Double { right - left }
  var height: Double { bottom - top }
  var centerX: Double { (left + right) / 2 }
  var centerY: Double { (top + bottom) / 2 }

  func contains(_ x: Double, _ y: Double) -> Bool {
    x >= left && x <= right && y >= top && y <= bottom
  }
}

/// The part of the crop frame a finger holds.
enum CropHandle: Equatable {
  case none, topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, interior
}

/// The free-form crop editor (CropImageView): edge and corner handles and a movable inside,
/// a frame never smaller than `minimum` and never outside the photo.
enum CropGeometry {
  /// Touch radius of a handle (24dp).
  static let touchRadius: Double = 24
  /// The smallest crop side (56dp).
  static let minimum: Double = 56
  /// Length of a handle's arm (18dp).
  static let handleLength: Double = 18

  /// The photo fitted into the space, centred (`recomputeFit`).
  static func fit(imageWidth: Double, imageHeight: Double, into space: CropFrame) -> CropFrame {
    guard imageWidth > 0, imageHeight > 0, space.width > 0, space.height > 0 else {
      return CropFrame(left: 0, top: 0, right: 0, bottom: 0)
    }
    let scale = min(space.width / imageWidth, space.height / imageHeight)
    let w = imageWidth * scale
    let h = imageHeight * scale
    let x = space.left + (space.width - w) / 2
    let y = space.top + (space.height - h) / 2
    return CropFrame(left: x, top: y, right: x + w, bottom: y + h)
  }

  /// Which handle a touch at (x, y) takes: the side midpoints first, then the corners, then
  /// the inside (`hitTest`).
  static func handle(x: Double, y: Double, crop: CropFrame) -> CropHandle {
    func near(_ px: Double, _ py: Double) -> Bool {
      ((x - px) * (x - px) + (y - py) * (y - py)).squareRoot() <= touchRadius
    }
    if near(crop.centerX, crop.top) { return .top }
    if near(crop.centerX, crop.bottom) { return .bottom }
    if near(crop.left, crop.centerY) { return .left }
    if near(crop.right, crop.centerY) { return .right }
    if near(crop.left, crop.top) { return .topLeft }
    if near(crop.right, crop.top) { return .topRight }
    if near(crop.left, crop.bottom) { return .bottomLeft }
    if near(crop.right, crop.bottom) { return .bottomRight }
    if crop.contains(x, y) { return .interior }
    return .none
  }

  /// The crop after a finger moved one handle by (dx, dy) (`applyDrag`).
  static func drag(_ crop: CropFrame, _ handle: CropHandle, dx: Double, dy: Double, image: CropFrame)
    -> CropFrame
  {
    let minW = min(minimum, image.width)
    let minH = min(minimum, image.height)
    var c = crop
    func moveLeft() { c.left = clamp(c.left + dx, image.left, c.right - minW) }
    func moveRight() { c.right = clamp(c.right + dx, c.left + minW, image.right) }
    func moveTop() { c.top = clamp(c.top + dy, image.top, c.bottom - minH) }
    func moveBottom() { c.bottom = clamp(c.bottom + dy, c.top + minH, image.bottom) }
    switch handle {
    case .interior:
      var ndx = dx
      var ndy = dy
      if c.left + ndx < image.left { ndx = image.left - c.left }
      if c.right + ndx > image.right { ndx = image.right - c.right }
      if c.top + ndy < image.top { ndy = image.top - c.top }
      if c.bottom + ndy > image.bottom { ndy = image.bottom - c.bottom }
      c = CropFrame(left: c.left + ndx, top: c.top + ndy, right: c.right + ndx, bottom: c.bottom + ndy)
    case .left: moveLeft()
    case .right: moveRight()
    case .top: moveTop()
    case .bottom: moveBottom()
    case .topLeft:
      moveLeft()
      moveTop()
    case .topRight:
      moveRight()
      moveTop()
    case .bottomLeft:
      moveLeft()
      moveBottom()
    case .bottomRight:
      moveRight()
      moveBottom()
    case .none: break
    }
    return c
  }

  /// The crop in the photo's own pixels: (x, y, width, height), at least one pixel.
  static func pixels(_ crop: CropFrame, image: CropFrame, pixelWidth: Int, pixelHeight: Int)
    -> (x: Int, y: Int, width: Int, height: Int)
  {
    guard image.width > 0 else { return (0, 0, max(1, pixelWidth), max(1, pixelHeight)) }
    let scale = Double(pixelWidth) / image.width
    func px(_ v: Double, _ limit: Int) -> Int { min(limit, max(0, Int((v * scale).rounded()))) }
    let l = px(crop.left - image.left, pixelWidth)
    let t = px(crop.top - image.top, pixelHeight)
    let r = px(crop.right - image.left, pixelWidth)
    let b = px(crop.bottom - image.top, pixelHeight)
    return (l, t, max(1, r - l), max(1, b - t))
  }

  private static func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double {
    min(max(v, low), max(low, high))
  }
}
