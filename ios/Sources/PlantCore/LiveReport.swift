import Foundation

// The numbers a user may share after a pass (Android's `LiveSessionReport`, with the same keys).

/// The local vote is frozen before confirmation so an audit can measure disagreements.
struct LiveTrackReport: Encodable, Equatable {
  var id: Int
  var views: Int
  var probabilities: [String: Float]
  var state: LeafState
  var confirmed_class: String?
  var audit = false
  /// The server answer for this leaf came from Frontier, not Gamma.
  var frontier = false

  private enum CodingKeys: String, CodingKey {
    case id, views, probabilities, state, confirmed_class, audit, frontier
  }

  func encode(to encoder: Encoder) throws {
    var out = encoder.container(keyedBy: CodingKeys.self)
    try out.encode(id, forKey: .id)
    try out.encode(views, forKey: .views)
    try out.encode(probabilities, forKey: .probabilities)
    try out.encode(state, forKey: .state)
    try out.encode(confirmed_class, forKey: .confirmed_class)
    try out.encode(audit, forKey: .audit)
    try out.encode(frontier, forKey: .frontier)
  }
}

/// Explicit, image-free allowlist for a user-shared report. Never serialize the server's answer,
/// the AR session, a camera frame or the ledger itself. Track IDs start again at one each pass,
/// and a human links repeat passes to a plant.
struct LiveSessionReport: Encodable, Equatable {
  var device_model: String
  var elapsed_ms: Int
  var frames: Int
  var mean_analysis_ms: Double
  var thermal_status: Int
  var input_size: Int?
  var detector_ms: Double?
  var aqua_ms: Double?
  var total_tracks = 0
  var tracks = [LiveTrackReport]()
  var delegate = "none"
  var model_version: String?
  var completed = false
  var ar_sectors: Int?
  var peak_memory_mb: Int?
  /// The pass reached its goal. `end_reason` tells why the others ended.
  var covered = false
  var frontier_status: String?
  var scan_type = ScanType.leafByLeaf
  var sample_target: Int?
  var detector_frames = 0
  var tiled_frames = 0
  var tiled_ms: Double?
  var full_only_ms: Double?
  var prepare_ms: Double?
  var runner_ms: Double?
  var crop_checks = 0
  var small_crops = 0
  var aqua_calls = 0
  var views_per_track = [Int](repeating: 0, count: EvidenceLedger.maxViews + 1)
  var convert_mean_ms: Double?
  var convert_p90_ms: Double?
  var detect_inference_mean_ms: Double?
  var detect_inference_p90_ms: Double?
  var detect_frame_mean_ms: Double?
  var detect_frame_p90_ms: Double?
  var decode_nms_mean_ms: Double?
  var decode_nms_p90_ms: Double?
  var tracker_mean_ms: Double?
  var tracker_p90_ms: Double?
  var aqua_crop_mean_ms: Double?
  var aqua_crop_p90_ms: Double?
  var aqua_inference_mean_ms: Double?
  var aqua_inference_p90_ms: Double?
  var aqua_frame_mean_ms: Double?
  var aqua_frame_p90_ms: Double?
  var jpeg_mean_ms: Double?
  var jpeg_p90_ms: Double?
  var detector_accelerator: String?
  var aqua_accelerator: String?
  var fallback_reason: String?
  var xnnpack_threads: Int?
  var thermal_start: Float?
  var thermal_end: Float?
  /// "covered", "idle", "time" or "user". Nil when the pass was closed without an end.
  var end_reason: String?
  /// Leaves the pass gave up on: too small, blurred or refused by Aqua every time.
  var skipped = 0
  /// The correction applied to the votes of this pass. A new fit has to undo it, so it is always
  /// written.
  var track_temperature: Float = 1

  var inference: Bool { input_size != nil }

  /// Elapsed time spans the first and last analysed frames, i.e. n - 1 intervals.
  var fps: Double {
    elapsed_ms > 0 ? Double(max(frames - 1, 0)) * 1000 / Double(elapsed_ms) : 0
  }

  var new_ids_per_frame: Double {
    detector_frames > 0 ? Double(total_tracks) / Double(detector_frames) : 0
  }

  /// The report after the whole batch was answered.
  func reviewed(_ outcome: LiveReviewOutcome) -> LiveSessionReport {
    var report = self
    report.frontier_status = outcome.frontierStatus
    for i in report.tracks.indices {
      let id = report.tracks[i].id
      report.tracks[i].confirmed_class = outcome.confirmed[id]
      report.tracks[i].audit = outcome.audits.contains(id)
      report.tracks[i].frontier = outcome.rechecked.contains(id)
    }
    return report
  }

  func json() -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try? encoder.encode(self)
  }

  private enum CodingKeys: String, CodingKey {
    case device_model, elapsed_ms, frames, mean_analysis_ms, thermal_status, input_size,
      detector_ms, aqua_ms, total_tracks, tracks, delegate, model_version, completed, ar_sectors,
      peak_memory_mb, covered, frontier_status, scan_type, sample_target, detector_frames,
      tiled_frames, tiled_ms, full_only_ms, prepare_ms, runner_ms, crop_checks, small_crops,
      aqua_calls, views_per_track, convert_mean_ms, convert_p90_ms, detect_inference_mean_ms,
      detect_inference_p90_ms, detect_frame_mean_ms, detect_frame_p90_ms, decode_nms_mean_ms,
      decode_nms_p90_ms, tracker_mean_ms, tracker_p90_ms, aqua_crop_mean_ms, aqua_crop_p90_ms,
      aqua_inference_mean_ms, aqua_inference_p90_ms, aqua_frame_mean_ms, aqua_frame_p90_ms,
      jpeg_mean_ms, jpeg_p90_ms, detector_accelerator, aqua_accelerator, fallback_reason,
      xnnpack_threads, thermal_start, thermal_end, end_reason, skipped, track_temperature,
      inference, fps, achieved_fps, new_ids_per_frame
  }

  /// Every key is always there, null when a value is missing: the audit reads them by name.
  func encode(to encoder: Encoder) throws {
    var out = encoder.container(keyedBy: CodingKeys.self)
    try out.encode(device_model, forKey: .device_model)
    try out.encode(elapsed_ms, forKey: .elapsed_ms)
    try out.encode(frames, forKey: .frames)
    try out.encode(mean_analysis_ms, forKey: .mean_analysis_ms)
    try out.encode(thermal_status, forKey: .thermal_status)
    try out.encode(input_size, forKey: .input_size)
    try out.encode(detector_ms, forKey: .detector_ms)
    try out.encode(aqua_ms, forKey: .aqua_ms)
    try out.encode(total_tracks, forKey: .total_tracks)
    try out.encode(tracks, forKey: .tracks)
    try out.encode(delegate, forKey: .delegate)
    try out.encode(model_version, forKey: .model_version)
    try out.encode(completed, forKey: .completed)
    try out.encode(ar_sectors, forKey: .ar_sectors)
    try out.encode(peak_memory_mb, forKey: .peak_memory_mb)
    try out.encode(covered, forKey: .covered)
    try out.encode(frontier_status, forKey: .frontier_status)
    try out.encode(scan_type, forKey: .scan_type)
    try out.encode(sample_target, forKey: .sample_target)
    try out.encode(detector_frames, forKey: .detector_frames)
    try out.encode(tiled_frames, forKey: .tiled_frames)
    try out.encode(tiled_ms, forKey: .tiled_ms)
    try out.encode(full_only_ms, forKey: .full_only_ms)
    try out.encode(prepare_ms, forKey: .prepare_ms)
    try out.encode(runner_ms, forKey: .runner_ms)
    try out.encode(crop_checks, forKey: .crop_checks)
    try out.encode(small_crops, forKey: .small_crops)
    try out.encode(aqua_calls, forKey: .aqua_calls)
    try out.encode(views_per_track, forKey: .views_per_track)
    try out.encode(convert_mean_ms, forKey: .convert_mean_ms)
    try out.encode(convert_p90_ms, forKey: .convert_p90_ms)
    try out.encode(detect_inference_mean_ms, forKey: .detect_inference_mean_ms)
    try out.encode(detect_inference_p90_ms, forKey: .detect_inference_p90_ms)
    try out.encode(detect_frame_mean_ms, forKey: .detect_frame_mean_ms)
    try out.encode(detect_frame_p90_ms, forKey: .detect_frame_p90_ms)
    try out.encode(decode_nms_mean_ms, forKey: .decode_nms_mean_ms)
    try out.encode(decode_nms_p90_ms, forKey: .decode_nms_p90_ms)
    try out.encode(tracker_mean_ms, forKey: .tracker_mean_ms)
    try out.encode(tracker_p90_ms, forKey: .tracker_p90_ms)
    try out.encode(aqua_crop_mean_ms, forKey: .aqua_crop_mean_ms)
    try out.encode(aqua_crop_p90_ms, forKey: .aqua_crop_p90_ms)
    try out.encode(aqua_inference_mean_ms, forKey: .aqua_inference_mean_ms)
    try out.encode(aqua_inference_p90_ms, forKey: .aqua_inference_p90_ms)
    try out.encode(aqua_frame_mean_ms, forKey: .aqua_frame_mean_ms)
    try out.encode(aqua_frame_p90_ms, forKey: .aqua_frame_p90_ms)
    try out.encode(jpeg_mean_ms, forKey: .jpeg_mean_ms)
    try out.encode(jpeg_p90_ms, forKey: .jpeg_p90_ms)
    try out.encode(detector_accelerator, forKey: .detector_accelerator)
    try out.encode(aqua_accelerator, forKey: .aqua_accelerator)
    try out.encode(fallback_reason, forKey: .fallback_reason)
    try out.encode(xnnpack_threads, forKey: .xnnpack_threads)
    try out.encode(thermal_start, forKey: .thermal_start)
    try out.encode(thermal_end, forKey: .thermal_end)
    try out.encode(end_reason, forKey: .end_reason)
    try out.encode(skipped, forKey: .skipped)
    try out.encode(track_temperature, forKey: .track_temperature)
    try out.encode(inference, forKey: .inference)
    try out.encode(fps, forKey: .fps)
    try out.encode(fps, forKey: .achieved_fps)
    try out.encode(new_ids_per_frame, forKey: .new_ids_per_frame)
  }
}
