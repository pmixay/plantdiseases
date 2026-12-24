import CoreML
import CoreVideo
import Foundation
#if SWIFT_PACKAGE
  @testable import PlantCore
#endif

/// Spatial detector heads and the classifier vector share one FP16 storage contract.
struct LiveOutput {
  let name: String
  let shape: [Int]
  let stride: Int

  func backing() throws -> MLMultiArray {
    let width = shape.last!
    let height = shape.dropLast().reduce(1, *)
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
    var pixel: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_OneComponent16Half,
                              attributes as CFDictionary, &pixel) == kCVReturnSuccess, let pixel
    else { throw APIError.unavailable }
    return MLMultiArray(pixelBuffer: pixel, shape: shape.map { NSNumber(value: $0) })
  }

  struct Values {
    let data: UnsafeMutableBufferPointer<Float16>
    let strides: [Int]
    let width: Int
    subscript(_ index: Int) -> Float {
      if strides.count == 2 { return Float(data[index * strides[1]]) }
      let row = index / width
      let offset = row / width * strides[1] + row % width * strides[2] + index % width * strides[3]
      return Float(data[offset])
    }
  }

  func read(_ result: MLFeatureProvider, _ body: (Values) throws -> Void) throws {
    guard let array = result.featureValue(for: name)?.multiArrayValue, array.dataType == .float16,
      array.shape.map(\.intValue) == shape else { throw APIError.invalid }
    try array.withUnsafeMutableBytes { bytes, strides in
      let values = bytes.bindMemory(to: Float16.self)
      guard strides.count == shape.count, strides.allSatisfy({ $0 >= 0 }) else { throw APIError.invalid }
      let end = shape.indices.reduce(0) { $0 + (shape[$1] - 1) * strides[$1] }
      guard end < values.count else { throw APIError.invalid }
      try body(Values(data: values, strides: strides, width: shape.last!))
    }
  }
}
