import Foundation

/// Every number the live scan is tuned by, with the names and values of Android's
/// `LiveTuning.kt`: `LiveTuningTests` reads that file and fails when one differs, so keep one
/// plain constant per line. All values are provisional until the test on real phones.
enum LiveTuning {
  /// This many judgeable leaves in two updates within the window switch to a sample of the plant.
  static let DENSE_LEAVES = 9
  static let DENSE_WINDOW_MS = 3_000

  /// Leaves wanted from a dense plant: as many as one request may carry.
  static let SAMPLE_SIZE = 8

  /// Without a credited leaf, sample mode goes back at or below this many visible leaves.
  static let DENSE_EXIT = 6

  /// In 2D at most two leaves are credited per window, so one spot cannot fill the sample.
  static let SAMPLE_SPACING_MS = 1_500

  /// Accepted looks, and the time since the first one, that settle a leaf without a firm verdict.
  static let SETTLE_LOOKS = 3
  static let SETTLE_MS = 700

  /// The same for a suspicious leaf.
  static let FLAG_LOOKS = 5
  static let FLAG_MS = 1_500

  /// Failed looks over at least this long, without one accepted, give up on a leaf.
  static let SKIP_ATTEMPTS = 4
  static let SKIP_MS = 2_500

  /// After a failed look other leaves go first for this long.
  static let LOOK_RETRY_MS = 600

  /// Looks per update on the CPU and on an accelerated detector.
  static let INSPECTIONS = 2
  static let INSPECTIONS_FAST = 3

  /// Two views are independent from this angle between their directions, or this change of
  /// distance.
  static let VIEW_DEGREES: Float = 15
  static let VIEW_DISTANCE: Float = 0.25

  /// Nothing new for this long confirms a reached goal, so leaves that come into view one after
  /// another count.
  static let COVERED_QUIET_MS = 1_500

  /// Nothing new for this long ends the pass, once enough leaves have photos and it ran long
  /// enough.
  static let IDLE_FINISH_MS = 4_000
  static let MIN_PHOTOS = 3
  static let MIN_SCAN_MS = 6_000

  /// Since the first photo. Then the pass ends with what it has.
  static let MAX_SCAN_MS = 25_000

  /// A gap between updates counts as at most this much scanning, so a pause cannot end the pass.
  static let MAX_STEP_MS = 1_000

  /// Automatic zoom: leaves too small for the wait take one step in, at most so many changes per
  /// pass.
  static let ZOOM_STEP: Float = 1.4
  static let ZOOM_MAX: Float = 2.5
  static let ZOOM_WAIT_MS = 1_200
  static let ZOOM_CHANGES = 4

  /// One step back: leaves lost for this long after a step, or a box above this share of a frame
  /// side.
  static let ZOOM_LOST_MS = 1_500
  static let ZOOM_LARGE: Float = 0.85

  /// Distinct azimuth sectors, of 12, that make an AR walk enough.
  static let AR_MIN_ANGLES = 3
  static let ANCHOR_RETRY_MS = 500

  /// Upload long side, a leaf's least short side in camera pixels, and where size stops helping
  /// its rank.
  static let PHOTO_MAX_SIDE = 1024
  static let PHOTO_MIN_SIDE = 160
  static let PHOTO_GOOD_SIDE = 448

  /// Where size stops adding weight to a vote.
  static let VOTE_GOOD_SIDE = 320

  /// A hint stays this long, unless the next one is about light.
  static let HINT_MS = 900
}
