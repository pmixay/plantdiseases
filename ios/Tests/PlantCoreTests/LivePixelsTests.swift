import Foundation
import XCTest

@testable import PlantCore

/// Android's `QualityViewTest` and `LivePixelTest`.
final class LivePixelsTests: XCTestCase {
  private struct Crops: Decodable { let crops: [Crop] }

  /// The generator of `live_blur.json`, which the server's `test_blur_parity.py` draws the same
  /// way.
  private struct Crop: Decodable {
    let name: String
    let width: Int
    let height: Int
    let pattern: String
    let period: Int
    let low: Int
    let high: Int
    let noise: Int
    let seed: Int
    let server_variance: Double

    var pixels: [UInt32] {
      var state = seed
      return (0..<width * height).map { i in
        var gray = clean(i % width, i / width)
        if noise > 0 {
          state = (state * 1_103_515_245 + 12_345) & 0x7fff_ffff
          gray += (state >> 16) % (2 * noise + 1) - noise
        }
        return 0xFF00_0000 | UInt32(min(max(gray, 0), 255)) * 0x010101
      }
    }

    private func clean(_ x: Int, _ y: Int) -> Int {
      if pattern == "checker" { return (x / period + y / period) % 2 == 0 ? low : high }
      let phase = (x + y) % period
      return low + (high - low) * min(phase, period - phase) * 2 / period
    }
  }

  private let whole = Box(left: 0, top: 0, right: 1, bottom: 1)

  private func view(_ pixels: [UInt32], _ width: Int, _ height: Int) -> QualityView {
    UprightImage.of(pixels, width, height) { QualityView($0, PixelArea(whole, width, height)) }
  }

  func testBlurAgreesWithTheServerOnNoisySharpAndBlurredCrops() throws {
    let fixture: Crops = try LiveSources.cases("live_blur")
    let crops = fixture.crops
    XCTAssertTrue(crops.contains { $0.server_variance < BlurGate.varianceFloor && $0.noise > 0 })
    XCTAssertTrue(crops.contains { $0.server_variance >= BlurGate.varianceFloor })
    for crop in crops {
      let phone = view(crop.pixels, crop.width, crop.height).variance
      let sharp = crop.server_variance >= BlurGate.varianceFloor
      XCTAssertEqual(phone >= BlurGate.varianceFloor, sharp, crop.name)
      XCTAssertEqual(phone, crop.server_variance, accuracy: crop.server_variance * 0.15, crop.name)
    }
  }

  private func rgb(_ pixels: [UInt32]) -> [UInt8] {
    pixels.flatMap { [UInt8($0 >> 16 & 255), UInt8($0 >> 8 & 255), UInt8($0 & 255)] }
  }

  func testALargeCropShrinksAsPillowDoesAndASmallOneKeepsItsPixels() {
    let pixels = (0..<901 * 673).map { 0xFF00_0000 | UInt32($0 % 251) * 0x010101 }
    let shrunk = view(pixels, 901, 673)
    XCTAssertEqual([shrunk.width, shrunk.height], [320, 239])
    XCTAssertEqual(
      rgb(shrunk.pixels),
      PilResize.resize(
        rgb(pixels), channels: 3, width: 901, height: 673, outWidth: 320, outHeight: 239))
    // The short side is cut to whole pixels, not rounded.
    let narrow = view(Array(pixels.prefix(500 * 901)), 500, 901)
    XCTAssertEqual([narrow.width, narrow.height], [177, 320])
    let small = Array(pixels.prefix(300 * 40))
    let kept = view(small, 300, 40)
    XCTAssertEqual([kept.width, kept.height], [300, 40])
    XCTAssertEqual(kept.pixels, small)
  }

  func testExposureIsTheMeanLumaOfTheCrop() {
    let half = (0..<40 * 20).map { UInt32($0 % 40 < 20 ? 0xFF00_0000 : 0xFFFF_FFFF) }
    XCTAssertEqual(view(half, 40, 20).exposure, 0.5, accuracy: 0.005)
    let white = [UInt32](repeating: .max, count: 500 * 400)
    XCTAssertEqual(view(white, 500, 400).exposure, 1, accuracy: 0.005)
    let green = [UInt32](repeating: 0xFF00_FF00, count: 100)
    XCTAssertEqual(view(green, 10, 10).exposure, Float(149) / 255, accuracy: 0.0001)
  }

  func testPlannedResizeMatchesPillowOnStridedRandomCropsAndRepeatedCalls() {
    var random = SplitMix(389)
    var orders = Set<Bool>()
    for trial in 0..<60 {
      let w = random.next(1..<140)
      let h = random.next(1..<140)
      let outWidth = trial % 3 == 0 ? w : random.next(1..<120)
      let outHeight = trial % 5 == 0 ? h : random.next(1..<120)
      if w != outWidth && h != outHeight {
        orders.insert(h > outHeight && h - outHeight > (w - outWidth) * 2)
      }
      let plan = ResizePlan(w, h, outWidth, outHeight)
      let stride = w + 9
      for _ in 0..<2 {
        let pixels = (0..<stride * (h + 2)).map { _ in UInt32(truncatingIfNeeded: random.next()) }
        let area = (0..<h).flatMap { y in pixels[((y + 1) * stride + 4)...].prefix(w) }
        let actual = pixels.withUnsafeBufferPointer {
          let image = UprightImage(
            $0.baseAddress!, width: w + 6, height: h + 2, stride: stride)
          return plan.resize(image, x: 4, y: 1)
        }
        let expected = PilResize.resize(
          rgb(area), channels: 3, width: w, height: h, outWidth: outWidth, outHeight: outHeight)
        XCTAssertEqual(rgb(actual), expected, "\(w)x\(h) to \(outWidth)x\(outHeight)")
      }
    }
    // Both orders of the two passes were tried.
    XCTAssertEqual(orders.count, 2)
  }

  func testTheVarianceIsThatOfTheNeighbourLaplacianInPillowsGrey() {
    var dot = [UInt32](repeating: 0xFF00_0000, count: 25)
    dot[12] = 0xFFFF_FFFF
    // One -4 x 255 and four 255 among nine places.
    let one = 255.0 * 255
    XCTAssertEqual(
      QualityView(pixels: dot, width: 5, height: 5).variance, one * 20 / 9, accuracy: 0.001)
    dot[12] = 0xFFFF_0000
    // Pure red is 76 in Pillow's grey.
    XCTAssertEqual(
      QualityView(pixels: dot, width: 5, height: 5).variance, 76.0 * 76 * 20 / 9, accuracy: 0.001)
    XCTAssertEqual(QualityView(pixels: dot, width: 2, height: 9).variance, 0)
  }

  func testAppearanceUsesNeighbourContrastAcrossResolutions() {
    func hash(_ scale: Int, reverse: Bool) -> Int64? {
      let pixels = (0..<72 * scale * scale).map { i -> UInt32 in
        let x = i % (9 * scale) / scale
        return UInt32(reverse ? 8 - x : x) * 0x101010
      }
      return QualityView(pixels: pixels, width: 9 * scale, height: 8 * scale).differenceHash
    }
    XCTAssertEqual(hash(3, reverse: false), 0)
    XCTAssertEqual(hash(3, reverse: true), -1)
    XCTAssertEqual(hash(5, reverse: true), -1)
    let pixels = [UInt32](repeating: 0, count: 100)
    XCTAssertNil(QualityView(pixels: pixels, width: 8, height: 12).differenceHash)
    XCTAssertNil(QualityView(pixels: pixels, width: 12, height: 7).differenceHash)
    // The first bit is the first pair of the first row, and the ninth starts the second row.
    for (x, y, bit) in [(0, 0, 0), (7, 0, 7), (0, 1, 8), (7, 7, 63)] {
      var spot = [UInt32](repeating: 0, count: 72)
      spot[y * 9 + x] = 0xFFFFFF
      let hash = QualityView(pixels: spot, width: 9, height: 8).differenceHash
      XCTAssertEqual(hash.map(UInt64.init(bitPattern:)), 1 << UInt64(bit), "\(x) \(y)")
    }
  }

  func testALeafPhotoKeepsANarrowMarginAndMarksItsTarget() {
    let middle = LeafCrop(Box(left: 0.4, top: 0.4, right: 0.6, bottom: 0.6), 1000, 2000)
    XCTAssertTrue((379...380).contains(middle.area.left))
    XCTAssertTrue((759...760).contains(middle.area.top))
    XCTAssertTrue((240...242).contains(middle.area.width))
    XCTAssertTrue((480...482).contains(middle.area.height))
    XCTAssertEqual(middle.target.left, 0.083, accuracy: 0.01)
    XCTAssertEqual(middle.target.bottom, 0.917, accuracy: 0.01)
    XCTAssertGreaterThanOrEqual(middle.target.width * middle.target.height, 0.6)
    let full = LeafCrop(whole, 640, 480)
    XCTAssertEqual(full.target, whole)
    XCTAssertEqual(full.area, PixelArea(whole, 640, 480))
    XCTAssertEqual([full.area.width, full.area.height], [640, 480])
  }

  func testAnAreaNeverLeavesTheImageAndIsNeverEmpty() {
    let corner = PixelArea(Box(left: 0.999, top: 0.999, right: 1, bottom: 1), 100, 50)
    XCTAssertEqual([corner.left, corner.top, corner.width, corner.height], [99, 49, 1, 1])
    let outside = PixelArea(Box(left: -0.2, top: -0.1, right: 1.3, bottom: 1.2), 100, 50)
    XCTAssertEqual([outside.left, outside.top, outside.width, outside.height], [0, 0, 100, 50])
    let part = PixelArea(Box(left: 0.101, top: 0.101, right: 0.501, bottom: 0.501), 100, 100)
    XCTAssertEqual([part.left, part.top, part.width, part.height], [10, 10, 41, 41])
    let fitted = PixelArea(whole, 3000, 1000).fitted(1024)
    XCTAssertEqual([fitted.width, fitted.height], [1024, 341])
    let kept = PixelArea(whole, 300, 100).fitted(1024)
    XCTAssertEqual([kept.width, kept.height], [300, 100])
  }

  func testCameraPlanesBecomeAnUprightPictureWithPaddedRowsAndHalfSizeColour() {
    // Three by two pixels in rows of five bytes, one pair of colour bytes for two columns.
    let luma: [UInt8] = [60, 80, 90, 0, 0, 100, 110, 120, 0, 0]
    let chroma: [UInt8] = [90, 141, 159, 141, 0, 0]
    func colour(_ index: Int) -> UInt32 {
      let y = Double(luma[index / 3 * 5 + index % 3])
      let cb = (index % 3 == 2 ? 159.0 : 90) - 128
      let cr = 141.0 - 128
      let parts = [y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb]
      return parts.reduce(0xFF) { $0 << 8 | UInt32(min(max(($1 + 0.5).rounded(.down), 0), 255)) }
    }
    let rotations = [
      0: [0, 1, 2, 3, 4, 5], 90: [3, 0, 4, 1, 5, 2], 180: [5, 4, 3, 2, 1, 0],
      270: [2, 5, 1, 4, 0, 3],
    ]
    let converter = UprightYuv()
    for (degrees, order) in rotations.sorted(by: { $0.key < $1.key }) {
      converter.convert(
        luma: luma, lumaStride: 5, chroma: chroma, chromaStride: 6, width: 3, height: 2,
        rotation: degrees)
      XCTAssertEqual(converter.pixels, order.map(colour), "\(degrees)")
    }
  }

  func testCameraPlanesUseTheFullRange() {
    func pixel(_ y: UInt8, _ cb: UInt8, _ cr: UInt8) -> UInt32 {
      let converter = UprightYuv()
      converter.convert(
        luma: [y, y], lumaStride: 2, chroma: [cb, cr], chromaStride: 2, width: 2, height: 1,
        rotation: 0)
      return converter.pixels[0]
    }
    XCTAssertEqual(pixel(255, 128, 128), 0xFFFF_FFFF)
    XCTAssertEqual(pixel(0, 128, 128), 0xFF00_0000)
    XCTAssertEqual(pixel(128, 128, 128), 0xFF80_8080)
    XCTAssertEqual(pixel(255, 255, 255) >> 16 & 255, 255)
    XCTAssertEqual(pixel(0, 0, 0), 0xFF00_8700)
  }
}

/// A repeatable generator, so a failure can be run again.
struct SplitMix: RandomNumberGenerator {
  private var state: UInt64

  init(_ seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  mutating func next(_ range: Range<Int>) -> Int { Int.random(in: range, using: &self) }
}
