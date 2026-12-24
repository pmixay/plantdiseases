import Foundation

// What the pass does with the camera itself (Android's `AutoZoom` and `LeafMetering`).

/// A visible leaf and the short side of its crop in camera pixels.
struct LeafSize: Equatable {
  var box: Box
  var shortSidePx: Int
}

/// Zooms in when every leaf is too small for a photo, and back out when a step lost the leaves or
/// made one fill the frame. One instance per 2D pass. The caller sets the returned ratio on the
/// camera and tells the pass about it, so tracks keep their identity.
struct AutoZoom {
  private let limit: Float
  private var smallSince: Int?
  private var lostSince: Int?
  private var changes = 0
  private var manual = false

  init(maxRatio: Float = LiveTuning.ZOOM_MAX) {
    limit = min(maxRatio, LiveTuning.ZOOM_MAX)
  }

  /// The new zoom ratio, or nil to leave the camera alone. A pinch leaves the zoom to the user.
  mutating func update(_ now: Int, _ leaves: [LeafSize], ratio: Float, pinched: Bool) -> Float? {
    if pinched { manual = true }
    if manual { return nil }
    let small =
      !leaves.isEmpty && leaves.allSatisfy { $0.shortSidePx < LiveTuning.PHOTO_MIN_SIDE }
    smallSince = small ? smallSince ?? now : nil
    lostSince = leaves.isEmpty ? lostSince ?? now : nil
    let large = leaves.contains { max($0.box.width, $0.box.height) > LiveTuning.ZOOM_LARGE }
    let zoomed = changes > 0 && ratio > 1
    let next: Float
    // The way back out stays open after the last change, or the pass could end up looking at a
    // close-up of nothing.
    if zoomed && (large || Self.lasted(lostSince, now, LiveTuning.ZOOM_LOST_MS)) {
      next = max(ratio / LiveTuning.ZOOM_STEP, 1)
    } else if changes < LiveTuning.ZOOM_CHANGES && ratio < limit
      && Self.lasted(smallSince, now, LiveTuning.ZOOM_WAIT_MS)
    {
      next = min(ratio * LiveTuning.ZOOM_STEP, limit)
    } else {
      return nil
    }
    changes += 1
    smallSince = nil
    lostSince = nil
    return next
  }

  private static func lasted(_ since: Int?, _ now: Int, _ wait: Int) -> Bool {
    since.map { now - $0 >= wait } ?? false
  }

  /// `width` and `height` are the camera image's. An object Aqua refuses at full size is no leaf
  /// to zoom for, and must not hold the zoom back.
  static func sizes(_ leaves: [VisibleLeaf], _ width: Int, _ height: Int) -> [LeafSize] {
    leaves.compactMap { leaf in
      let side = Int(min(leaf.box.width * Float(width), leaf.box.height * Float(height)))
      if leaf.skipped && side >= LiveTuning.PHOTO_MIN_SIDE { return nil }
      return LeafSize(box: leaf.box, shortSidePx: side)
    }
  }
}

/// Where the camera should focus and measure the light: on the tapped leaf or the largest one,
/// not again while that leaf stays where it is. A tap by hand has priority for a while.
struct LeafMetering {
  private var next = 0
  private var previous: VisibleLeaf?

  mutating func tapped(_ now: Int) {
    next = now + 5_000
    previous = nil
  }

  mutating func target(_ leaves: [VisibleLeaf], _ now: Int) -> Box? {
    if now < next { return nil }
    let largest = leaves.max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    guard let main = leaves.first(where: \.locked) ?? largest else { return nil }
    if let previous, main.id == previous.id, main.box.iou(previous.box) >= 0.6, now < next + 4_000 {
      return nil
    }
    next = now + 4_000
    previous = main
    return main.box
  }
}
