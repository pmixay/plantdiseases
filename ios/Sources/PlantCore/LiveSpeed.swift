import Foundation

// How fast a pass runs and what it took (Android's `Speed`).

/// Nanoseconds of a clock that never goes back.
func liveClockNanos() -> Int { Int(DispatchTime.now().uptimeNanoseconds) }

/// Leaves one core for the camera, the screen and ARKit while using the fast ones.
enum CpuThreadRule {
  static func choose(_ processors: Int) -> Int {
    processors <= 1 ? 1 : min(4, max(2, processors - 1))
  }
}

/// Frame pacing. The camera drops frames while a pass is busy, so a cool phone runs as fast as it
/// can up to 15 updates a second. A headroom of 1 is where severe throttling starts.
enum FramePace {
  static let warm: Float = 0.85
  static let hot: Float = 0.95

  static func intervalMs(_ headroom: Float?) -> Int {
    guard let headroom, headroom >= warm else { return 66 }
    return headroom < hot ? 125 : 200
  }

  /// iOS names four states where Android gives a number: nominal, fair, serious and critical, 0
  /// to 3 as `ProcessInfo.ThermalState` counts them. Each maps to a headroom with its pace. It is
  /// for the pace only: the report leaves `thermal_start` and `thermal_end` empty on an iPhone.
  static func headroom(thermalState: Int) -> Float {
    switch thermalState {
    case ..<1: return 0.5
    case 1: return warm
    default: return thermalState == 2 ? hot : 1
    }
  }
}

/// Android returns NaN when the headroom is polled too often. Keep the last good reading.
struct ThermalSampler {
  private static let pollMs = 10_000

  private let read: () -> Float?
  private var polledMs: Int?
  private(set) var first: Float?
  private(set) var latest: Float?

  init(_ read: @escaping () -> Float?) {
    self.read = read
  }

  mutating func at(_ nowMs: Int) -> Float? {
    if let polledMs, nowMs - polledMs < Self.pollMs { return latest }
    polledMs = nowMs
    if let value = read(), value.isFinite {
      latest = value
      if first == nil { first = value }
    }
    return latest
  }
}

struct StageAggregate: Equatable {
  var meanMs: Double?
  var p90Ms: Double?
  var count = 0
}

/// Keeps an exact mean and a uniform reservoir for p90 on long, untimed passes.
final class TimingSamples {
  private static let capacity = 4096

  private var values = [Double]()
  private var count = 0
  private var total = 0.0
  private var cached: StageAggregate?

  func add(nanos: Int) {
    if nanos < 0 { return }
    let ms = Double(nanos) / 1e6
    total += ms
    count += 1
    cached = nil
    if values.count < Self.capacity { return values.append(ms) }
    let index = Int.random(in: 0..<count)
    if index < values.count { values[index] = ms }
  }

  func aggregate() -> StageAggregate {
    if let cached { return cached }
    if count == 0 { return StageAggregate() }
    let sorted = values.sorted()
    let p90 = sorted[Int((Double(sorted.count) * 0.90).rounded(.up)) - 1]
    let result = StageAggregate(meanMs: total / Double(count), p90Ms: p90, count: count)
    cached = result
    return result
  }
}
