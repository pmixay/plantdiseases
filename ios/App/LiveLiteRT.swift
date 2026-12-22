import CoreVideo
import Foundation
import LiteRT

/// The pinned TensorFlowLite wrapper omits delegates. The separate LiteRT
/// product discovers the embedded LiteRtMetalAccelerator framework at runtime.
private final class LiveLiteRunner {
  let model: CompiledModel
  let inputs, outputs: [TensorBuffer]
  let metal: Bool
  private let lookup: [Float]

  init(data: Data, release: LiveRelease, metal: Bool) throws {
    let options = try LiteRT.Options()
    try options.setHardwareAccelerators(metal ? [.gpu] : [.cpu])
    let model = try CompiledModel(data: data, environment: LiteRT.Environment(), options: options)
    let input = try model.inputTensorType(inputIndex: 0)
    let output = try model.outputTensorType(outputIndex: 0)
    guard input.elementType == .float32, input.layout.dimensions == [1, 640, 640, 3],
      output.elementType == .float32, output.layout.dimensions == [1, 8400, 5]
        || output.layout.dimensions == [8400, 5] else { throw APIError.invalid }
    if metal {
      guard try model.isFullyAccelerated() else { throw APIError.unavailable }
    }
    inputs = try model.createInputBuffers()
    outputs = try model.createOutputBuffers()
    self.model = model
    self.metal = metal
    var table = [Float]()
    for c in 0..<3 {
      for v in 0...255 { table.append((Float(v) / 255 - release.mean[c]) / release.std[c]) }
    }
    lookup = table
    guard inputs.count == 1, outputs.count == 1, inputs[0].size == 640 * 640 * 3 * 4,
      outputs[0].size == 42000 * 4 else { throw APIError.invalid }
  }

  func prepare(_ image: CVPixelBuffer) throws {
    guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw APIError.invalid }
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(image) else { throw APIError.invalid }
    let input = try inputs[0].lock(mode: .write).assumingMemoryBound(to: Float.self)
    for y in 0..<640 {
      let line = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
      for x in 0..<640 {
        let i = (y * 640 + x) * 3
        input[i] = lookup[Int(line[4*x+2])]
        input[i+1] = lookup[256 + Int(line[4*x+1])]
        input[i+2] = lookup[512 + Int(line[4*x])]
      }
    }
    try inputs[0].unlock()
  }

  func run(_ body: (UnsafeBufferPointer<Float>) throws -> Void) throws {
    try model.run(inputs: inputs, outputs: outputs)
    let pointer = try outputs[0].lock(mode: .read).assumingMemoryBound(to: Float.self)
    do {
      try body(UnsafeBufferPointer(start: pointer, count: 42000))
    } catch {
      try? outputs[0].unlock()
      throw error
    }
    try outputs[0].unlock()
  }
}

actor LeafDetectorLiteRT: LeafDetecting {
  private var busy = false
  private let pixels: LivePixels
  private let cpu: LiveLiteRunner
  private var runner: LiveLiteRunner
  private let decoder: LiveDecoder
  private(set) var backend: LiveBackend

  init(data: Data, release: LiveRelease) throws {
    let pixels = try LivePixels(side: 640)
    let cpu = try LiveLiteRunner(data: data, release: release, metal: false)
    try pixels.probe()
    try cpu.prepare(pixels.image)
    var expected = [Float]()
    try cpu.run { values in
      guard values.allSatisfy({ $0.isFinite }) else { throw APIError.invalid }
      expected = Array(values)
    }
    var selected = cpu
    var started = LiveTiming.now
    try cpu.run { _ in }
    var warmMS = LiveTiming.now - started
    do {
      let gpu = try LiveLiteRunner(data: data, release: release, metal: true)
      try gpu.prepare(pixels.image)
      try gpu.run { actual in
        for i in actual.indices {
          let tolerance: Float = i % 5 == 4 ? 0.01 : 2 + 0.01 * abs(expected[i])
          guard abs(actual[i] - expected[i]) <= tolerance else { throw APIError.invalid }
          if i % 5 == 4 && (actual[i] >= release.thresholds.score) != (expected[i] >= release.thresholds.score) {
            throw APIError.invalid
          }
        }
      }
      started = LiveTiming.now
      try gpu.run { _ in }
      warmMS = LiveTiming.now - started
      selected = gpu
    } catch {
      selected = cpu
    }
    self.pixels = pixels
    self.cpu = cpu
    self.runner = selected
    decoder = LiveDecoder(release.thresholds)
    backend = LiveBackend(name: selected.metal ? "litert-metal" : "litert-cpu",
                          warmMS: warmMS, plannedOperations: [:])
  }

  func detect(_ frame: LiveFrame, region: LiveRegion? = nil) async throws -> LiveSample<[LiveBox]> {
    guard !busy else { throw LiveSkip.busy }
    busy = true
    defer { busy = false }
    try Task.checkCancellation()
    let thermal = ProcessInfo.processInfo.thermalState
    if thermal == .critical { throw LiveSkip.hot }
    let start = LiveTiming.now
    let geometry = try frame.geometry(region: region)
    if frame.prepared == nil { try await pixels.render(frame, geometry) }
    while true {
      do {
        try runner.prepare(frame.prepared ?? pixels.image)
        let ready = LiveTiming.now
        var done = ready
        decoder.reset()
        try runner.run { v in
          done = LiveTiming.now
          for i in stride(from: 0, to: v.count, by: 5) {
            try decoder.accept(LiveRow(cx: v[i], cy: v[i+1], w: v[i+2], h: v[i+3], score: v[i+4]),
                               geometry: geometry)
          }
        }
        let boxes = decoder.finish()
        return LiveSample(value: boxes, timing: LiveTiming(
          prepareMS: ready - start, predictionMS: done - ready, decodeMS: LiveTiming.now - done,
          backend: backend.name, thermal: thermal))
      } catch {
        guard runner.metal else { throw error }
        runner = cpu
        backend = LiveBackend(name: "litert-cpu", warmMS: 0, plannedOperations: [:])
      }
    }
  }
}

actor LiveAquaCPU: LeafClassifying {
  private let profile: AquaProfile
  private let model: CompiledModel
  private let inputs, outputs: [TensorBuffer]
  private let pixels: LivePixels
  private let lookup: [Float]
  private var logits: [Float]
  private var busy = false

  init(bytes: Data, profile: AquaProfile) throws {
    let options = try LiteRT.Options()
    try options.setHardwareAccelerators([.cpu])
    let model = try CompiledModel(data: bytes, environment: LiteRT.Environment(), options: options)
    let input = try model.inputTensorType(inputIndex: 0)
    let output = try model.outputTensorType(outputIndex: 0)
    let side = profile.inputSize, count = profile.classNames.count
    guard input.elementType == .float32, input.layout.dimensions == [1, side, side, 3],
      output.elementType == .float32, output.layout.dimensions == [1, count] else { throw APIError.invalid }
    let inputs = try model.createInputBuffers(), outputs = try model.createOutputBuffers()
    guard inputs.count == 1, outputs.count == 1, inputs[0].size == side * side * 12,
      outputs[0].size == count * 4 else { throw APIError.invalid }
    self.profile = profile
    self.model = model
    self.inputs = inputs
    self.outputs = outputs
    pixels = try LivePixels(side: side)
    logits = Array(repeating: 0, count: count)
    var table = [Float]()
    for c in 0..<3 {
      for value in 0...255 { table.append((Float(value) / 255 - profile.mean[c]) / profile.std[c]) }
    }
    lookup = table
  }

  private func prepare() throws {
    let image = pixels.image
    guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw APIError.invalid }
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(image) else { throw APIError.invalid }
    let input = try inputs[0].lock(mode: .write).assumingMemoryBound(to: Float.self)
    let side = profile.inputSize
    for y in 0..<side {
      let line = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
      for x in 0..<side {
        let i = (y * side + x) * 3
        input[i] = lookup[Int(line[4*x+2])]
        input[i+1] = lookup[256 + Int(line[4*x+1])]
        input[i+2] = lookup[512 + Int(line[4*x])]
      }
    }
    try inputs[0].unlock()
  }

  func classify(_ frame: LiveFrame, region: LiveRegion) async throws -> LiveSample<Diagnosis> {
    guard !busy else { throw LiveSkip.busy }
    let thermal = ProcessInfo.processInfo.thermalState
    guard thermal != .critical else { throw LiveSkip.hot }
    busy = true
    defer { busy = false }
    let start = LiveTiming.now
    try await pixels.render(frame, frame.geometry(region: region, aqua: profile))
    try Task.checkCancellation()
    try prepare()
    let ready = LiveTiming.now
    try model.run(inputs: inputs, outputs: outputs)
    let done = LiveTiming.now
    let pointer = try outputs[0].lock(mode: .read).assumingMemoryBound(to: Float.self)
    for i in logits.indices { logits[i] = pointer[i] }
    try outputs[0].unlock()
    let diagnosis = try AquaVerdict.diagnosis(logits: logits, profile: profile).validated()
    return LiveSample(value: diagnosis, timing: LiveTiming(
      prepareMS: ready - start, predictionMS: done - ready, decodeMS: LiveTiming.now - done,
      backend: "litert-cpu", thermal: thermal))
  }
}
