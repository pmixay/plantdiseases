import Foundation

/// The on-device classifier of a pass: how to feed it, and the app's interpreter, which takes the
/// input floats and returns one logit per class.
struct LiveAqua {
  let profile: AquaProfile
  let run: ([Float]) throws -> [Float]

  /// The class distribution, and whether the model refused the picture.
  func classify(_ image: UprightImage, _ area: PixelArea) throws -> (
    probabilities: [String: Float], refused: Bool
  ) {
    let logits = try run(profile.input(image, area))
    guard logits.count == profile.classNames.count, let best = logits.max(),
      logits.allSatisfy(\.isFinite)
    else { throw APIError.invalid }
    let weights = logits.map { exp($0 - best) }
    let sum = weights.reduce(0, +)
    return (
      Dictionary(uniqueKeysWithValues: zip(profile.classNames, weights.map { $0 / sum })),
      profile.outOfDistribution(logits)
    )
  }
}

extension AquaProfile {
  /// `input(_:channels:width:height:)` for a region of the camera image, read in place.
  func input(_ image: UprightImage, _ area: PixelArea) -> [Float] {
    let target = resizedSize(width: area.width, height: area.height)
    let resized = ResizePlan(area.width, area.height, target.width, target.height)
      .resize(image, x: area.left, y: area.top)
    let left = Self.centerCropOffset(target.width, inputSize)
    let top = Self.centerCropOffset(target.height, inputSize)
    var out = [Float]()
    out.reserveCapacity(inputSize * inputSize * 3)
    for y in 0..<inputSize {
      for x in 0..<inputSize {
        let pixel = resized[(top + y) * target.width + left + x]
        for c in 0..<3 {
          let value = pixel >> UInt32(16 - 8 * c) & 255
          out.append((Float(value) / 255 - mean[c]) / std[c])
        }
      }
    }
    return out
  }
}

/// Coordinates, votes and leaf photos of one update always come from the same upright camera
/// image (Android's `LiveFrameAnalyzer`). One instance per pass, for one thread.
/// `trackTemperature` comes from the live manifest.
final class LiveFrameAnalyzer {
  /// Encodes packed pixels of a width and a height as a JPEG of a quality in 0...1.
  typealias JpegEncoder = (_ pixels: [UInt32], _ width: Int, _ height: Int, _ quality: Double) ->
    Data?

  private static let qualities = [0.9, 0.75]

  private let detector: LeafDetector
  private let aqua: LiveAqua?
  private let encoder: JpegEncoder
  private let temperature: Float
  private lazy var pass = LivePass(temperature: temperature) { [unowned self] box in
    observed.flatMap { encodeLeaf($0, box) }
  }
  private var observed: UprightImage?
  private var failure: Error?
  private var pace = HintPace()
  private var cadence = TileCadence()
  private var detectorNs = 0
  private var detectorCalls = 0
  private var tiledNs = 0
  private var tiledCalls = 0
  private var cropChecks = 0
  private var smallCrops = 0
  private var aquaNs = 0
  private var aquaCalls = 0
  private let cropTiming = TimingSamples()
  private let aquaTiming = TimingSamples()
  private let aquaFrameTiming = TimingSamples()
  private let jpegTiming = TimingSamples()

  init(
    detector: LeafDetector, aqua: LiveAqua?, trackTemperature: Float,
    encoder: @escaping JpegEncoder
  ) {
    self.detector = detector
    self.aqua = aqua
    self.encoder = encoder
    temperature = trackTemperature
  }

  func lock(_ id: Int?) { pass.lock(id) }

  /// Tell the pass that the camera picture grew by `ratio` around its centre.
  func rescale(_ ratio: Float) { pass.rescale(ratio) }

  /// Leaves of one frame for the automatic anchor. Nothing of it enters the pass.
  func locate(_ image: UprightImage) throws -> [Box] {
    try detector.detect(image).filter { $0.score >= LeafTracker.startScore }.map(\.box)
  }

  /// `pose` is the camera's place around the plant and `depth` the frame's depth, both only in
  /// AR. An error of a model is thrown: the pass is then of no use.
  func analyze(
    _ image: UprightImage, _ timestampMs: Int, pose: LeafPose? = nil,
    depth: ArDepthSnapshot? = nil, headroom: Float? = nil
  ) throws -> LivePassFrame {
    let tiled = cadence.next(timestampMs, cpu: !detector.accelerated, headroom: headroom)
    let start = liveClockNanos()
    let detections = try detector.detect(image, tiled: tiled)
    let elapsed = liveClockNanos() - start
    if tiled {
      tiledNs += elapsed
      tiledCalls += 1
    }
    detectorNs += elapsed
    detectorCalls += 1
    let aquaBefore = aquaNs
    observed = image
    defer { observed = nil }
    pass.inspections =
      detector.accelerated ? LiveTuning.INSPECTIONS_FAST : LiveTuning.INSPECTIONS
    var frame = pass.observe(
      detections, timestampMs, depth: depth, sector: pose?.cameraSector,
      inspect: { track in
        let relative = track.world.flatMap { depth?.relativePose($0) } ?? pose
        return inspect(image, track.box, relative)
      }, encode: { [unowned self] in encodeFrame(image) })
    if let failure { throw failure }
    if aquaNs != aquaBefore { aquaFrameTiming.add(nanos: aquaNs - aquaBefore) }
    frame.hint = pace.next(frame.hint, timestampMs)
    return frame
  }

  func finish(_ metrics: LiveSessionReport, _ reason: EndReason) -> LivePassEnd {
    pass.finish(snapshot(metrics), reason)
  }

  func snapshot(_ metrics: LiveSessionReport) -> LiveSessionReport {
    func mean(_ nanos: Int, _ calls: Int) -> Double? {
      calls > 0 ? Double(nanos) / 1e6 / Double(calls) : nil
    }
    let timing = detector.timing
    var report = pass.snapshot(metrics)
    report.model_version = detector.modelVersion
    report.input_size = detector.profile.inputSize
    report.delegate = detector.delegate
    report.detector_accelerator = detector.delegate
    report.aqua_accelerator = aqua == nil ? nil : "cpu-xnnpack"
    report.detector_ms = mean(detectorNs, detectorCalls)
    report.detector_frames = detectorCalls
    report.tiled_frames = tiledCalls
    report.tiled_ms = mean(tiledNs, tiledCalls)
    report.full_only_ms = mean(detectorNs - tiledNs, detectorCalls - tiledCalls)
    report.prepare_ms = mean(timing.prepareNs, detectorCalls)
    report.runner_ms = mean(timing.runnerNs, detectorCalls)
    report.crop_checks = cropChecks
    report.small_crops = smallCrops
    report.aqua_calls = aquaCalls
    report.aqua_ms = mean(aquaNs, aquaCalls)
    let inference = timing.inference.aggregate()
    report.detect_inference_mean_ms = inference.meanMs
    report.detect_inference_p90_ms = inference.p90Ms
    let whole = timing.frame.aggregate()
    report.detect_frame_mean_ms = whole.meanMs
    report.detect_frame_p90_ms = whole.p90Ms
    let decode = timing.decode.aggregate()
    report.decode_nms_mean_ms = decode.meanMs
    report.decode_nms_p90_ms = decode.p90Ms
    let tracker = pass.trackerTiming.aggregate()
    report.tracker_mean_ms = tracker.meanMs
    report.tracker_p90_ms = tracker.p90Ms
    let crop = cropTiming.aggregate()
    report.aqua_crop_mean_ms = crop.meanMs
    report.aqua_crop_p90_ms = crop.p90Ms
    let classifier = aquaTiming.aggregate()
    report.aqua_inference_mean_ms = classifier.meanMs
    report.aqua_inference_p90_ms = classifier.p90Ms
    let looks = aquaFrameTiming.aggregate()
    report.aqua_frame_mean_ms = looks.meanMs
    report.aqua_frame_p90_ms = looks.p90Ms
    let jpeg = jpegTiming.aggregate()
    report.jpeg_mean_ms = jpeg.meanMs
    report.jpeg_p90_ms = jpeg.p90Ms
    return report
  }

  private func inspect(_ image: UprightImage, _ box: Box, _ pose: LeafPose?) -> LeafObservation {
    let start = liveClockNanos()
    let area = PixelArea(box, image.width, image.height)
    let view = QualityView(image, area)
    let quality = Quality(
      cropShortSidePx: min(area.width, area.height), blurVariance: view.variance,
      exposure: view.exposure)
    cropChecks += 1
    if quality.tooSmall { smallCrops += 1 }
    var observation = LeafObservation(quality: quality, pose: pose)
    cropTiming.add(nanos: liveClockNanos() - start)
    guard quality.usable, let aqua else { return observation }

    let begin = liveClockNanos()
    do {
      let prediction = try aqua.classify(image, area)
      observation.probabilities = prediction.probabilities
      observation.abstained = prediction.refused
      observation.appearance = view.differenceHash
    } catch {
      failure = error
    }
    let inference = liveClockNanos() - begin
    aquaNs += inference
    aquaCalls += 1
    aquaTiming.add(nanos: inference)
    return observation
  }

  private func encodeFrame(_ image: UprightImage) -> Data? {
    encode(image, PixelArea(Box(left: 0, top: 0, right: 1, bottom: 1), image.width, image.height))?
      .jpeg
  }

  /// One leaf from the full-resolution camera image.
  private func encodeLeaf(_ image: UprightImage, _ box: Box) -> LeafPhoto? {
    let crop = LeafCrop(box, image.width, image.height)
    return encode(image, crop.area).map {
      LeafPhoto(jpeg: $0.jpeg, box: crop.target, width: $0.width, height: $0.height)
    }
  }

  private func encode(_ image: UprightImage, _ area: PixelArea)
    -> (jpeg: Data, width: Int, height: Int)?
  {
    let start = liveClockNanos()
    defer { jpegTiming.add(nanos: liveClockNanos() - start) }
    let (width, height) = area.fitted(LiveTuning.PHOTO_MAX_SIDE)
    let pixels = ResizePlan(area.width, area.height, width, height)
      .resize(image, x: area.left, y: area.top)
    for quality in Self.qualities {
      if let jpeg = encoder(pixels, width, height, quality),
        (1...UploadGuard.maxBytes).contains(jpeg.count)
      {
        return (jpeg, width, height)
      }
    }
    return nil
  }
}
