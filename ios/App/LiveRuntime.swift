import CoreML
import CoreVideo
import Foundation

struct LiveTiming {
  let prepareMS, predictionMS, decodeMS: Double
  let backend: String
  let thermal: ProcessInfo.ThermalState

  static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

  static var minimumSpacingMS: Int {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return 66
    case .fair: return 100
    case .serious: return 125
    case .critical: return 200
    @unknown default: return 200
    }
  }
}

struct LiveSample<Value> {
  let value: Value
  let timing: LiveTiming
}

struct LiveBackend {
  let name: String
  let warmMS: Double
  /// MLComputePlan estimates preferred placement. Only Instruments can trace actual execution.
  let plannedOperations: [String: [String]]
}

enum LiveSkip: Error { case busy, hot }

protocol LeafDetecting: Actor {
  var backend: LiveBackend { get }
  func detect(_ frame: LiveFrame, region: LiveRegion?) async throws -> LiveSample<[LiveBox]>
}

private enum LiveTarget: String, CaseIterable {
  case neural, all, cpu

  var units: MLComputeUnits {
    switch self {
    case .neural: return .cpuAndNeuralEngine
    case .all: return .all
    case .cpu: return .cpuOnly
    }
  }
}

private struct LiveOutput {
  let name: String
  let shape: [Int]
  let stride: Int

  func read(_ result: MLFeatureProvider, _ body: (UnsafeBufferPointer<Float>) throws -> Void) throws {
    guard let array = result.featureValue(for: name)?.multiArrayValue, array.dataType == .float32,
      array.shape.count == shape.count else { throw APIError.invalid }
    let dimensions = array.shape
    // Never index padded storage as a packed output. Backings are allocated contiguous.
    var step = 1
    let strides = array.strides
    for i in shape.indices.reversed() {
      guard dimensions[i].intValue == shape[i], shape[i] == 1 || strides[i].intValue == step
      else { throw APIError.invalid }
      step *= shape[i]
    }
    try array.withUnsafeBufferPointer(ofType: Float.self) { values in
      guard values.count >= step else { throw APIError.invalid }
      try body(values)
    }
  }
}

/// One program, one pixel buffer, one set of client-owned output backings.
/// Owned by a single actor, which drops overlapping requests even across awaits.
final class LiveProgram {
  private let url: URL
  private let key: String
  private let pixels: LivePixels
  private let input: MLDictionaryFeatureProvider
  private let options = MLPredictionOptions()
  private let outputs: [LiveOutput]
  private let golden: Data
  private let threshold: Float
  private var model: MLModel?
  private var remaining = LiveTarget.allCases
  private(set) var backend = LiveBackend(name: "", warmMS: 0, plannedOperations: [:])

  init(folder: URL, digest: String, threshold: Float, classes: Int? = nil) throws {
    let name = classes == nil ? "detector" : "aqua"
    let side = classes == nil ? 640 : 224
    url = folder.appendingPathComponent(name + ".mlmodelc")
    key = "live.v1.\(ProcessInfo.processInfo.operatingSystemVersionString).\(digest).\(name)"
    self.threshold = threshold
    golden = try Data(contentsOf: folder.appendingPathComponent(name + ".f32"))
    guard golden.count == (classes ?? 42000) * 4 else { throw APIError.invalid }
    let pixels = try LivePixels(side: side)
    self.pixels = pixels
    input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pixels.image)])
    if let classes {
      outputs = [LiveOutput(name: "logits", shape: [1, classes], stride: 0)]
    } else {
      outputs = [8, 16, 32].map { s in
        LiveOutput(name: "p\(s)", shape: [1, 5, 640 / s, 640 / s], stride: s)
      }
    }
    var storage = [String: Any]()
    for output in outputs {
      storage[output.name] = try MLMultiArray(shape: output.shape.map { NSNumber(value: $0) }, dataType: .float32)
    }
    options.outputBackings = storage
  }

  private func placement(_ config: MLModelConfiguration) async -> [String: [String]] {
    guard let plan = try? await MLComputePlan.load(contentsOf: url, configuration: config),
      case .program(let program) = plan.modelStructure, let main = program.functions["main"]
    else { return [:] }
    var report = [String: [String]]()
    for (index, operation) in main.block.operations.enumerated() {
      let device: String
      switch plan.deviceUsage(for: operation)?.preferred {
      case .neuralEngine?: device = "ane"
      case .gpu?: device = "gpu"
      case .cpu?: device = "cpu"
      default: device = "unknown"
      }
      report[device, default: []].append("\(index) \(operation.operatorName)")
    }
    return report
  }

  private func load(_ target: LiveTarget, cached: Bool) async throws -> LiveBackend {
    var hints = MLOptimizationHints()
    hints.specializationStrategy = .fastPrediction
    hints.reshapeFrequency = .infrequent
    let config = MLModelConfiguration()
    config.optimizationHints = hints
    config.computeUnits = target.units
    let candidate = try await MLModel.load(contentsOf: url, configuration: config)
    let description = candidate.modelDescription
    guard description.inputDescriptionsByName.count == 1,
      let image = description.inputDescriptionsByName["image"]?.imageConstraint,
      image.pixelsWide == CVPixelBufferGetWidth(pixels.image), image.pixelsHigh == image.pixelsWide,
      image.pixelFormatType == kCVPixelFormatType_32BGRA,
      description.outputDescriptionsByName.count == outputs.count
    else { throw APIError.invalid }
    for output in outputs {
      guard let spec = description.outputDescriptionsByName[output.name]?.multiArrayConstraint,
        spec.shape.map(\.intValue) == output.shape, spec.dataType == .float32 else { throw APIError.invalid }
    }
    let plan = await placement(config)
    if target == .neural && !plan.isEmpty && plan["ane"] == nil { throw APIError.unavailable }
    try pixels.probe()
    let result = try await candidate.prediction(from: input, options: options)
    try validate(result)
    var elapsed = UserDefaults.standard.double(forKey: key + ".ms")
    if !cached || elapsed <= 0 {
      var samples = [Double]()
      for _ in 0..<3 {
        let start = LiveTiming.now
        _ = try await candidate.prediction(from: input, options: options)
        samples.append(LiveTiming.now - start)
      }
      elapsed = samples.sorted()[1]
    }
    model = candidate
    return LiveBackend(name: target.rawValue, warmMS: elapsed, plannedOperations: plan)
  }

  func open() async throws {
    let defaults = UserDefaults.standard
    let cached = defaults.string(forKey: key).flatMap(LiveTarget.init(rawValue:))
    if let cached { remaining = LiveTarget.allCases.filter { $0 == cached } + remaining.filter { $0 != cached } }
    try await advance(cached: cached)
  }

  private func advance(cached: LiveTarget? = nil) async throws {
    model = nil
    // Keep the GPU free when the first valid configuration fits the
    // nominal update interval. Otherwise compare the remaining medians.
    var best: (MLModel, LiveBackend)?
    var alternatives = [LiveTarget]()
    while !remaining.isEmpty {
      try Task.checkCancellation()
      let target = remaining.removeFirst()
      do {
        let report = try await load(target, cached: target == cached)
        guard let candidate = model else { throw APIError.unavailable }
        alternatives.append(target)
        if report.warmMS < (best?.1.warmMS ?? .infinity) { best = (candidate, report) }
        if target == cached || report.warmMS <= 66 { break }
      } catch {
        try Task.checkCancellation()
      }
    }
    guard let best else { throw APIError.unavailable }
    model = best.0
    backend = best.1
    remaining = alternatives.filter { $0.rawValue != backend.name } + remaining
    UserDefaults.standard.set(backend.name, forKey: key)
    UserDefaults.standard.set(backend.warmMS, forKey: key + ".ms")
  }

  private func rows(_ result: MLFeatureProvider, visit: (LiveRow, Int) throws -> Void) throws {
    var offset = 0
    for output in outputs {
      let side = 640 / output.stride
      let n = side * side
      try output.read(result) { v in
        for i in 0..<n {
          let row = LiveRow.decode(cell: i, stride: output.stride, l: v[i], t: v[n+i],
                                   r: v[2*n+i], b: v[3*n+i], score: v[4*n+i])
          try visit(row, offset + i)
        }
      }
      offset += n
    }
  }

  private func validate(_ result: MLFeatureProvider) throws {
    // Read unaligned little-endian values only during load, never on a camera frame.
    var reference = [Float](repeating: 0, count: golden.count / 4)
    _ = reference.withUnsafeMutableBytes { golden.copyBytes(to: $0) }
    try reference.withUnsafeBufferPointer { expected in
      guard expected.allSatisfy({ $0.isFinite }) else { throw APIError.invalid }
      if outputs.count == 1 {
        try outputs[0].read(result) { actual in
          for i in expected.indices {
            guard abs(expected[i] - actual[i]) <= 0.05 + abs(expected[i]) * 0.01 else { throw APIError.invalid }
          }
        }
      } else {
        try rows(result) { row, index in
          guard (0...1).contains(row.score), row.agrees(expected, at: index * 5, threshold: threshold)
          else { throw APIError.invalid }
        }
      }
    }
  }

  func detect(_ result: MLFeatureProvider, geometry: LiveGeometry, decoder: LiveDecoder) throws -> [LiveBox] {
    decoder.reset()
    try rows(result) { row, _ in try decoder.accept(row, geometry: geometry) }
    return decoder.finish()
  }

  func classify(_ result: MLFeatureProvider, logits: inout [Float], profile: AquaProfile) throws -> Diagnosis {
    try outputs[0].read(result) { values in
      for i in logits.indices { logits[i] = values[i] }
    }
    return try AquaVerdict.diagnosis(logits: logits, profile: profile).validated()
  }

  func run<T>(_ frame: LiveFrame, geometry: LiveGeometry,
              decode: (MLFeatureProvider) throws -> T) async throws -> LiveSample<T> {
    let thermal = ProcessInfo.processInfo.thermalState
    if thermal == .critical { throw LiveSkip.hot }
    while let active = model {
      try Task.checkCancellation()
      let start = LiveTiming.now
      try pixels.render(frame, geometry)
      let ready = LiveTiming.now
      do {
        let result = try await active.prediction(from: input, options: options)
        let done = LiveTiming.now
        let value = try decode(result)
        return LiveSample(value: value, timing: LiveTiming(
          prepareMS: ready - start, predictionMS: done - ready, decodeMS: LiveTiming.now - done,
          backend: backend.name, thermal: thermal))
      } catch {
        try Task.checkCancellation()
        // The probe overwrites the input. Prepare the original frame again after fallback.
        try await advance()
      }
    }
    throw APIError.unavailable
  }
}

actor LeafDetectorCoreML: LeafDetecting {
  private let program: LiveProgram
  private let decoder: LiveDecoder
  private var busy = false
  var backend: LiveBackend { program.backend }

  init(program: LiveProgram, thresholds: LiveThresholds) {
    self.program = program
    decoder = LiveDecoder(thresholds)
  }

  func detect(_ frame: LiveFrame, region: LiveRegion? = nil) async throws -> LiveSample<[LiveBox]> {
    guard !busy else { throw LiveSkip.busy }
    busy = true
    defer { busy = false }
    let geometry = try frame.geometry(region: region)
    return try await program.run(frame, geometry: geometry) { result in
      try program.detect(result, geometry: geometry, decoder: decoder)
    }
  }
}

actor AquaCoreML {
  private let program: LiveProgram
  private let profile: AquaProfile
  private var logits: [Float]
  private var busy = false
  var backend: LiveBackend { program.backend }

  init(program: LiveProgram, profile: AquaProfile) {
    self.program = program
    self.profile = profile
    logits = Array(repeating: 0, count: profile.classNames.count)
  }

  func classify(_ frame: LiveFrame, region: LiveRegion) async throws -> LiveSample<Diagnosis> {
    guard !busy else { throw LiveSkip.busy }
    guard ProcessInfo.processInfo.thermalState != .serious else { throw LiveSkip.hot }
    busy = true
    defer { busy = false }
    let geometry = try frame.geometry(region: region, aqua: profile)
    return try await program.run(frame, geometry: geometry) { result in
      try program.classify(result, logits: &logits, profile: profile)
    }
  }
}
