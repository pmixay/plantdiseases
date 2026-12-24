import Foundation

// When a pass is over and when the camera may give the next frame (Android's `LiveCoverage` and
// `LiveFrameGate`).

/// Why a pass ended. Each reason sends the photos the pass has. The raw value goes into the
/// report.
enum EndReason: String {
  /// Every wanted leaf is settled, no suspicion is open and no other leaf came into view for a
  /// moment.
  case covered
  /// Nothing new came for a while, and there are enough photos.
  case idle
  /// The pass reached its longest time.
  case time
  /// The user finished it, with at least one photo.
  case user
}

/// Paces the frames. The worker may finish another frame before the main thread handles the end
/// of a pass, so the camera thread and the worker may both use it.
final class LiveFrameGate {
  private let lock = NSLock()
  private var nextAt = 0

  func ready(_ now: Int) -> Bool { lock.withLock { now >= nextAt } }

  func stop() { lock.withLock { nextAt = .max } }

  func recorded(_ now: Int, headroom: Float?, _ frame: LivePassFrame?) {
    if frame?.endReason != nil { return stop() }
    lock.withLock { nextAt = now + FramePace.intervalMs(headroom) }
  }
}

/// The one place that decides when a pass ends by itself. One instance per pass. Without any
/// leaf photo a pass never ends, because there would be nothing to send.
struct LiveCoverage {
  // Scanning time, not the clock: a pause between two updates must not end the pass.
  private var elapsed = 0
  private var last: Int?
  private var firstLeaf: Int?
  private var firstPhoto: Int?
  private var newest = 0
  private var progress = 0
  private var wanted = 0

  /// `progress` counts first photos, settled leaves, credits and camera angles, and only grows.
  /// `blocked` is a tapped leaf in view that has no photo yet: only the longest time passes it.
  mutating func update(_ now: Int, _ frame: LivePassFrame, progress: Int, blocked: Bool)
    -> EndReason?
  {
    elapsed += min(max(now - (last ?? now), 0), LiveTuning.MAX_STEP_MS)
    last = now
    if progress > self.progress {
      self.progress = progress
      newest = elapsed
    }
    if !frame.leaves.isEmpty && firstLeaf == nil { firstLeaf = elapsed }
    if frame.photos > 0 && firstPhoto == nil { firstPhoto = elapsed }
    // The goal fades while the phone looks away. The plant still has as many leaves.
    if !frame.leaves.isEmpty && frame.target > 0 { wanted = frame.target }
    guard let firstPhoto else { return nil }
    if !blocked && covered(frame) { return .covered }
    if elapsed - firstPhoto >= LiveTuning.MAX_SCAN_MS { return .time }
    return !blocked && idle(frame) ? .idle : nil
  }

  /// The goal counts only leaves seen so far, and the first ones in view settle within a second.
  /// A sample and an AR walk take their time already.
  private func covered(_ frame: LivePassFrame) -> Bool {
    frame.covered
      && (frame.scanType == .sample || frame.angles != nil
        || elapsed - newest >= LiveTuning.COVERED_QUIET_MS)
  }

  private func idle(_ frame: LivePassFrame) -> Bool {
    guard let firstLeaf else { return false }
    return frame.photos >= min(LiveTuning.MIN_PHOTOS, wanted)
      && elapsed - newest >= LiveTuning.IDLE_FINISH_MS
      && elapsed - firstLeaf >= LiveTuning.MIN_SCAN_MS
  }
}
