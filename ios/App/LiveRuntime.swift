import CoreML
import CoreVideo
import Foundation

struct LiveTiming {
  let prepareMS, predictionMS, decodeMS: Double
  let backend: String
  let thermal: ProcessInfo.ThermalState

  static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

  static func minimumSpacingMS(_ backend: LiveBackend) -> Int {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return backend.counts["ane"] != nil && backend.warmMS <= 15 ? 33 : 66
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

enum LiveSkip: Error { case busy, hot }

protocol LeafDetecting: Actor {
  var backend: LiveBackend { get }
  func detect(_ frame: LiveFrame, region: LiveRegion?) async throws -> LiveSample<[LiveBox]>
}

/// Actor-owned, with at most one prediction in flight across awaits.
final class LiveProgram {
  private let url: URL
  private let digest: String
  private let pixels: LivePixels
  private let outputs: [LiveOutput]
  private let golden: Data
  private let threshold: Float
  private var prediction: (any LivePrediction)?
  private var alternate: (any LivePrediction)?
  private(set) var backend = LiveBackend()

  init(folder: URL, digest: String, threshold: Float, classes: Int? = nil) throws {
    let name = classes == nil ? "detector" : "aqua"
    let side = classes == nil ? 640 : 224
    url = folder.appendingPathComponent(name + ".mlmodelc")
    self.digest = digest
    self.threshold = threshold
    golden = try Data(contentsOf: folder.appendingPathComponent(name + ".f32"))
    guard golden.count == (classes ?? 42000) * 4 else { throw APIError.invalid }
    let pixels = try LivePixels(side: side)
    self.pixels = pixels
    if let classes {
      outputs = [LiveOutput(name: "logits", shape: [1, classes], stride: 0)]
    } else {
      outputs = [8, 16, 32].map { s in
        LiveOutput(name: "p\(s)", shape: [1, 5, 640 / s, 640 / s], stride: s)
      }
    }
  }

  private func placement(_ config: MLModelConfiguration) async {
    guard let plan = try? await MLComputePlan.load(contentsOf: url, configuration: config),
      case .program(let program) = plan.modelStructure, let main = program.functions["main"]
    else { return }
    for (index, operation) in main.block.operations.enumerated() {
      let device: String
      switch plan.deviceUsage(for: operation)?.preferred {
      case .neuralEngine?: device = "ane"
      case .gpu?: device = "gpu"
      case .cpu?: device = "cpu"
      default: device = "unknown"
      }
      backend.counts[device, default: 0] += 1
      if device != "ane" {
        backend.outsideANE.append(.init(index: index, name: operation.operatorName, device: device,
                                        cost: plan.estimatedCost(of: operation)?.weight))
      }
    }
  }

  private func median(_ path: any LivePrediction) async throws -> Double {
    try Task.checkCancellation()
    try validate(try await path.predict(pixels.image))
    var times = [Double]()
    for _ in 0..<3 {
      try Task.checkCancellation()
      let start = LiveTiming.now
      _ = try await path.predict(pixels.image)
      times.append(LiveTiming.now - start)
    }
    return times.sorted()[1]
  }

  private func load(cpu: Bool) async throws {
    var hints = MLOptimizationHints()
    hints.specializationStrategy = .fastPrediction
    hints.reshapeFrequency = .infrequent
    let config = MLModelConfiguration()
    config.optimizationHints = hints
    config.computeUnits = .all
    if cpu { config.computeUnits = .cpuOnly }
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
        spec.shape.map(\.intValue) == output.shape, spec.dataType == .float16 else { throw APIError.invalid }
    }
    try pixels.probe()
    let vision = try? VisionPrediction(candidate)
    let direct = try? DirectPrediction(candidate, outputs: outputs)
    var report = LiveBackend()
    report.name = cpu ? "cpuOnly" : "all"
    if let vision { report.visionMS = try? await median(vision) }
    if let direct { report.directMS = try? await median(direct) }
    try Task.checkCancellation()
    report.path = try LiveBackend.choose(vision: report.visionMS, direct: report.directMS)
    backend = report
    if report.path == .vision {
      prediction = vision
      if report.directMS != nil { alternate = direct }
    } else {
      prediction = direct
      if report.visionMS != nil { alternate = vision }
    }
    await placement(config)
    // Compare the same path without the GPU once per pack, OS and path.
    // This is diagnostic only and never changes the selected compute units.
    if !cpu {
      let system = ProcessInfo.processInfo.operatingSystemVersionString
      let key = "coreml.cpuAndNeuralEngine.\(system).\(digest).\(report.path.rawValue)"
      let previous = UserDefaults.standard.double(forKey: key)
      if previous > 0 {
        backend.neuralMS = previous
      } else {
        config.computeUnits = .cpuAndNeuralEngine
        if let other = try? await MLModel.load(contentsOf: url, configuration: config) {
          let elapsed: Double?
          switch report.path {
          case .vision: elapsed = try? await median(VisionPrediction(other))
          case .direct: elapsed = try? await median(DirectPrediction(other, outputs: outputs))
          }
          if let elapsed {
            backend.neuralMS = elapsed
            UserDefaults.standard.set(elapsed, forKey: key)
          }
        }
      }
    }
  }

  func open() async throws {
    do { try await load(cpu: false) }
    catch {
      try Task.checkCancellation()
      try await load(cpu: true)
    }
    try Task.checkCancellation()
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
            guard LiveBackend.agrees(logit: actual[i], expected: expected[i]) else { throw APIError.invalid }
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
    try Task.checkCancellation()
    let start = LiveTiming.now
    if frame.prepared == nil { try await pixels.render(frame, geometry) }
    let image = frame.prepared ?? pixels.image
    let ready = LiveTiming.now
    while let active = prediction {
      do {
        let result = try await active.predict(image)
        let done = LiveTiming.now
        let value = try decode(result)
        return LiveSample(value: value, timing: LiveTiming(
          prepareMS: ready - start, predictionMS: done - ready, decodeMS: LiveTiming.now - done,
          backend: backend.name, thermal: thermal))
      } catch {
        try Task.checkCancellation()
        guard let alternate else { throw error }
        prediction = alternate
        self.alternate = nil
        backend.path = backend.path == .vision ? .direct : .vision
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

protocol LeafClassifying: Actor {
  var backend: LiveBackend { get }
  func classify(_ frame: LiveFrame, region: LiveRegion) async throws -> LiveSample<Diagnosis>
}

actor AquaCoreML: LeafClassifying {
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
    busy = true
    defer { busy = false }
    let geometry = try frame.geometry(region: region, aqua: profile)
    return try await program.run(frame, geometry: geometry) { result in
      try program.classify(result, logits: &logits, profile: profile)
    }
  }
}
