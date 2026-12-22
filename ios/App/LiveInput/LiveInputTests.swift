#if SWIFT_PACKAGE
  import CoreVideo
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

    func testRotationTilePaddingAndFullRange() throws {
      guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
      let pixels = try LivePixels(side: 640)
      let source = try image(width: 8, height: 4)
      let frame = LiveFrame(buffer: source, rotation: .clockwise)
      try pixels.render(frame, frame.geometry(region: nil))
      XCTAssertNotNil(CVPixelBufferGetIOSurface(pixels.image))
      XCTAssertEqual(try rgb(pixels.image, 159, 0), [114, 114, 114])
      XCTAssertEqual(try rgb(pixels.image, 160, 0), [110, 110, 110])
      XCTAssertEqual(try rgb(pixels.image, 479, 639), [87, 87, 87])
      let tile = LiveRegion(x: 1, y: 2, width: 2, height: 2)
      try pixels.render(frame, frame.geometry(region: tile))
      XCTAssertEqual(try rgb(pixels.image, 0, 0), [102, 102, 102])
      let colour = try image(width: 8, height: 4, red: 178)
      let upright = LiveFrame(buffer: colour, rotation: .upright)
      let geometry = try upright.geometry(region: nil)
      try pixels.render(upright, geometry)
      XCTAssertEqual(try rgb(pixels.image, 0, 160), [150, 44, 80])
      CVBufferSetAttachment(colour, kCVImageBufferYCbCrMatrixKey,
                            kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
      try pixels.render(upright, geometry)
      XCTAssertEqual(try rgb(pixels.image, 0, 160), [159, 57, 80])
    }

    func testAquaVerticalFirstAndCentreCrop() throws {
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
      try pixels.render(frame, geometry)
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
