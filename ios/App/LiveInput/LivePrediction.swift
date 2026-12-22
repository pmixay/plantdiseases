import CoreML
import CoreVideo
import ImageIO
import Vision
#if SWIFT_PACKAGE
  @testable import PlantCore
#endif

protocol LivePrediction {
  func predict(_ image: CVPixelBuffer) async throws -> MLFeatureProvider
}

@available(iOS 18, macOS 15, *)
struct VisionPrediction: LivePrediction {
  private let request: CoreMLRequest

  init(_ model: MLModel) throws {
    var request = CoreMLRequest(model: try CoreMLModelContainer(model: model))
    // Metal has already applied the training filter and grey 114 letterbox.
    // Vision's resize and padding differ. Same-size upright BGRA makes this a 1:1 mapping.
    request.cropAndScaleAction = .scaleToFill
    self.request = request
  }

  func predict(_ image: CVPixelBuffer) async throws -> MLFeatureProvider {
    let results = try await request.perform(on: image, orientation: .up)
    var features = [String: Any]()
    for result in results {
      guard let value = result as? CoreMLFeatureValueObservation, features[value.featureName] == nil
      else { throw APIError.invalid }
      features[value.featureName] = MLFeatureValue(value.featureValue)
    }
    return try MLDictionaryFeatureProvider(dictionary: features)
  }
}

@available(iOS 18, macOS 15, *)
struct DirectPrediction: LivePrediction {
  private let model: MLModel
  private let options = MLPredictionOptions()

  init(_ model: MLModel, outputs: [LiveOutput]) throws {
    self.model = model
    var backings = [String: Any]()
    for output in outputs { backings[output.name] = try output.backing() }
    options.outputBackings = backings
  }

  func predict(_ image: CVPixelBuffer) async throws -> MLFeatureProvider {
    let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: image)])
    return try await model.prediction(from: input, options: options)
  }
}
