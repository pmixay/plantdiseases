#if SWIFT_PACKAGE
  import CoreVideo
  import CoreML
  import Foundation
  import Metal
  import XCTest
  @testable import PlantCore

  final class LiveInputTests: XCTestCase {
    private func image(width: Int, height: Int, red: UInt8 = 128) throws -> CVPixelBuffer {
      let attrs: [String: Any] = [
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
      ]
      var output: CVPixelBuffer?
      XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                         attrs as CFDictionary, &output), kCVReturnSuccess)
      let buffer = try XCTUnwrap(output)
      XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
      for plane in 0...1 {
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
        for y in 0..<(height >> plane) {
          let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
            .assumingMemoryBound(to: UInt8.self)
          for x in 0..<width {
            row[x] = plane == 0 ? UInt8((80 + 10 * y + x) % 256) : (x % 2 == 0 ? 128 : red)
          }
        }
      }
      CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                            kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
      return buffer
    }

    private func rgb(_ image: CVPixelBuffer, _ x: Int, _ y: Int) throws -> [UInt8] {
      XCTAssertEqual(CVPixelBufferLockBaseAddress(image, .readOnly), kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
      let p = try XCTUnwrap(CVPixelBufferGetBaseAddress(image))
        .advanced(by: y * CVPixelBufferGetBytesPerRow(image) + x * 4).assumingMemoryBound(to: UInt8.self)
      return [p[2], p[1], p[0]]
    }

    func testHalfOutputsReadPaddedRowsAndChannels() throws {
      for shape in [[1, 5, 20, 20], [1, 5, 40, 40], [1, 5, 80, 80], [1, 9]] {
        let output = LiveOutput(name: "scores", shape: shape, stride: 0)
        let array = try output.backing()
        let pixel = try XCTUnwrap(array.pixelBuffer)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(pixel))
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(pixel), kCVPixelFormatType_OneComponent16Half)
        let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel)
        XCTAssertEqual(width * height, shape.reduce(1, *))
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixel, []), kCVReturnSuccess)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel))
        for y in 0..<height {
          let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixel)).assumingMemoryBound(to: Float16.self)
          for x in 0..<width { row[x] = Float16((y * width + x) % 997) }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        let provider = try MLDictionaryFeatureProvider(dictionary: ["scores": MLFeatureValue(multiArray: array)])
        try output.read(provider) { values in
          for i in 0..<(width * height) { XCTAssertEqual(values[i], Float(i % 997)) }
        }
      }
    }

    func testOutputRejectsWrongTypeShapeAndGoldenValue() throws {
      let output = LiveOutput(name: "logits", shape: [1, 9], stride: 0)
      for array in [try MLMultiArray(shape: [1, 9], dataType: .float32),
                    try MLMultiArray(shape: [1, 8], dataType: .float16)] {
        let result = try MLDictionaryFeatureProvider(dictionary: ["logits": MLFeatureValue(multiArray: array)])
        XCTAssertThrowsError(try output.read(result) { _ in XCTFail("Invalid output accepted") })
      }
      let array = try MLMultiArray(shape: [1, 9], dataType: .float16)
      array[0] = 3
      let result = try MLDictionaryFeatureProvider(dictionary: ["logits": MLFeatureValue(multiArray: array)])
      try output.read(result) { values in
        XCTAssertTrue(LiveBackend.agrees(logit: values[0], expected: 3))
        XCTAssertFalse(LiveBackend.agrees(logit: values[0], expected: 2))
      }
    }

    func testBGRAUsesPillowRGBAndCentreCrop() async throws {
      guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
      let classes: [String: Any] = [
        "model_family": "aqua", "model_version": "v", "class_names": Diagnosis.labels,
        "training": ["img_size": 224, "eval_resize_ratio": 1.05],
        "inference": ["layout": "NHWC", "tta": "none", "output_semantics": "logits",
                      "normalize_mean": [0, 0, 0], "normalize_std": [1, 1, 1]] as [String: Any],
      ]
      let profile = try AquaProfile(classes: AquaJSON.parse(JSONSerialization.data(withJSONObject: classes)),
                                    version: "v")
      let w = 479, h = 311
      let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                  kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
      var buffer: CVPixelBuffer?
      XCTAssertEqual(CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer),
                     kCVReturnSuccess)
      let source = try XCTUnwrap(buffer)
      var reference = [UInt8]()
      XCTAssertEqual(CVPixelBufferLockBaseAddress(source, []), kCVReturnSuccess)
      let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(source))
      for y in 0..<h {
        let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(source)).assumingMemoryBound(to: UInt8.self)
        for x in 0..<w {
          let r = UInt8(truncatingIfNeeded: x * 7 + y)
          let g = UInt8(truncatingIfNeeded: y * 5)
          let b = UInt8(truncatingIfNeeded: x * y)
          reference += [r, g, b]
          row[4*x] = b
          row[4*x+1] = g
          row[4*x+2] = r
          row[4*x+3] = 255
        }
      }
      CVPixelBufferUnlockBaseAddress(source, [])
      let expected = profile.input(reference, channels: 3, width: w, height: h)
      let pixels = try LivePixels(side: 224)
      let frame = LiveFrame(buffer: source, rotation: .upright)
      try await pixels.render(frame, frame.geometry(region: nil, aqua: profile))
      for y in stride(from: 0, to: 224, by: 13) {
        for x in stride(from: 0, to: 224, by: 17) {
          let actual = try rgb(pixels.image, x, y)
          for c in 0..<3 { XCTAssertEqual(Float(actual[c]) / 255, expected[(224 * y + x) * 3 + c]) }
        }
      }
    }

    func testVisionPredictorOnGeneratedImageModel() async throws {
      guard #available(macOS 15, *) else { throw XCTSkip("Vision requires macOS 15") }
      guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
      // Encode a weightless RGB -> ReLU -> multiarray network in the temporary
      // directory using Apple's Model, FeatureTypes and NeuralNetwork proto fields.
      func varint(_ n: Int) -> [UInt8] {
        var value = n, bytes = [UInt8]()
        while value >= 128 {
          bytes.append(UInt8(value & 127) | 128)
          value >>= 7
        }
        return bytes + [UInt8(value)]
      }
      func number(_ field: Int, _ n: Int) -> [UInt8] { varint(field * 8) + varint(n) }
      func message(_ field: Int, _ bytes: [UInt8]) -> [UInt8] {
        varint(field * 8 + 2) + varint(bytes.count) + bytes
      }
      func name(_ field: Int, _ value: String) -> [UInt8] { message(field, Array(value.utf8)) }
      let image = number(1, 16) + number(2, 16) + number(3, 20)
      let array = message(1, [3, 16, 16]) + number(2, 65568)
      let input = name(1, "image") + message(3, message(4, image))
      let output = name(1, "scores") + message(3, message(5, array))
      let description = message(1, input) + message(10, output)
      let layer = name(1, "relu") + name(2, "image") + name(3, "scores") + message(130, message(10, []))
      let spec = number(1, 4) + message(2, description) + message(500, message(1, layer))
      let files = FileManager.default
      let url = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mlmodel")
      defer { try? files.removeItem(at: url) }
      try Data(spec).write(to: url)
      let compiled = try await MLModel.compileModel(at: url)
      defer { try? files.removeItem(at: compiled) }
      let config = MLModelConfiguration()
      config.computeUnits = .all
      let model = try await MLModel.load(contentsOf: compiled, configuration: config)
      let pixels = try LivePixels(side: 16)
      try pixels.probe()
      let result = try await VisionPrediction(model).predict(pixels.image)
      let values = try XCTUnwrap(result.featureValue(for: "scores")?.multiArrayValue)
      XCTAssertEqual(values.count, 3 * 16 * 16)
      XCTAssertEqual(values[1].floatValue, 17, accuracy: 0.1)
    }

    func testRotationTilePaddingAndFullRange() async throws {
      guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
      let pixels = try LivePixels(side: 640)
      let source = try image(width: 8, height: 4)
      let frame = LiveFrame(buffer: source, rotation: .clockwise)
      try await pixels.render(frame, frame.geometry(region: nil))
      XCTAssertNotNil(CVPixelBufferGetIOSurface(pixels.image))
      XCTAssertEqual(try rgb(pixels.image, 159, 0), [114, 114, 114])
      XCTAssertEqual(try rgb(pixels.image, 160, 0), [110, 110, 110])
      XCTAssertEqual(try rgb(pixels.image, 479, 639), [87, 87, 87])
      let tile = LiveRegion(x: 1, y: 2, width: 2, height: 2)
      try await pixels.render(frame, frame.geometry(region: tile))
      XCTAssertEqual(try rgb(pixels.image, 0, 0), [102, 102, 102])
      let colour = try image(width: 8, height: 4, red: 178)
      let upright = LiveFrame(buffer: colour, rotation: .upright)
      let geometry = try upright.geometry(region: nil)
      try await pixels.render(upright, geometry)
      XCTAssertEqual(try rgb(pixels.image, 0, 160), [150, 44, 80])
      CVBufferSetAttachment(colour, kCVImageBufferYCbCrMatrixKey,
                            kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
      try await pixels.render(upright, geometry)
      XCTAssertEqual(try rgb(pixels.image, 0, 160), [159, 57, 80])
    }

    func testAquaVerticalFirstAndCentreCrop() async throws {
      guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
      let classes: [String: Any] = [
        "model_family": "aqua", "model_version": "v", "class_names": Diagnosis.labels,
        "training": ["img_size": 224, "eval_resize_ratio": 1.05],
        "inference": ["layout": "NHWC", "tta": "none", "output_semantics": "logits",
                      "normalize_mean": [0, 0, 0], "normalize_std": [1, 1, 1]] as [String: Any],
      ]
      let profile = try AquaProfile(classes: AquaJSON.parse(JSONSerialization.data(withJSONObject: classes)),
                                    version: "v")
      let frame = LiveFrame(buffer: try image(width: 320, height: 800), rotation: .upright)
      let pixels = try LivePixels(side: 224)
      let geometry = try frame.geometry(region: nil, aqua: profile)
      XCTAssertTrue(geometry.verticalFirst)
      try await pixels.render(frame, geometry)
      var source = [UInt8]()
      for y in 0..<800 {
        for x in 0..<320 {
          let value = UInt8((80 + 10 * y + x) % 256)
          source += [value, value, value]
        }
      }
      let expected = profile.input(source, channels: 3, width: 320, height: 800)
      for y in stride(from: 0, to: 224, by: 13) {
        for x in stride(from: 0, to: 224, by: 17) {
          let actual = try rgb(pixels.image, x, y)
          XCTAssertEqual(Float(actual[0]) / 255, expected[(224 * y + x) * 3])
        }
      }
    }
  }
#endif
