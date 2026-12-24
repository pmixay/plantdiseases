import Foundation
import XCTest

@testable import PlantCore

/// Pins `PilResize` to Pillow's `Image.resize(size, Image.BILINEAR)`. The references are the
/// 64-bit FNV-1a of the output's RGB bytes in row order, computed with Pillow 13 on the
/// fixture Android's `PilResizeTest` and `server/tests/test_aqua_resize_parity.py` use
/// (those pin the same outputs by SHA-256).
///
/// Fixture: W x H RGB, pixel (x, y) = ((7x + 3y) % 256, (x*x + y) % 256, (x*y) % 256).
final class PilResizeTests: XCTestCase {
  private func fixture(_ width: Int, _ height: Int) -> [UInt8] {
    var out = [UInt8]()
    for y in 0..<height {
      for x in 0..<width {
        out += [UInt8((x * 7 + y * 3) % 256), UInt8((x * x + y) % 256), UInt8((x * y) % 256)]
      }
    }
    return out
  }

  private func fnv1a(_ bytes: [UInt8]) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in bytes {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    return hash
  }

  private func digest(_ width: Int, _ height: Int, _ outWidth: Int, _ outHeight: Int) -> UInt64 {
    fnv1a(
      PilResize.resize(
        fixture(width, height), channels: 3, width: width, height: height, outWidth: outWidth,
        outHeight: outHeight))
  }

  func testDownscaleMatchesPillow() {
    XCTAssertEqual(digest(96, 64, 29, 19), 0x5b24_84bc_afe8_53c4)
  }

  func testVerticalFirstDownscaleMatchesPillow() {
    // Height shrinks by more than twice the width: Pillow runs the vertical pass first.
    XCTAssertEqual(digest(64, 96, 40, 21), 0xba32_1973_f1dc_671e)
    XCTAssertEqual(digest(96, 64, 96, 23), 0x1939_e6e4_e439_eb2f)
  }

  func testUpscaleMatchesPillow() {
    XCTAssertEqual(digest(96, 64, 131, 87), 0x6aaf_58e9_0e5b_8675)
  }

  func testSameSizeIsACopyAndRGBAKeepsColour() {
    let rgb = fixture(17, 9)
    XCTAssertEqual(PilResize.resize(rgb, channels: 3, width: 17, height: 9, outWidth: 17, outHeight: 9), rgb)
    var rgba = [UInt8]()
    for i in 0..<(17 * 9) { rgba += rgb[i * 3..<i * 3 + 3] + [7] }
    XCTAssertEqual(PilResize.resize(rgba, channels: 4, width: 17, height: 9, outWidth: 17, outHeight: 9), rgb)
    XCTAssertEqual(
      PilResize.resize(rgba, channels: 4, width: 17, height: 9, outWidth: 5, outHeight: 3),
      PilResize.resize(rgb, channels: 3, width: 17, height: 9, outWidth: 5, outHeight: 3))
  }

  func testShrinkingFineTextureAveragesInsteadOfAliasing() {
    // A one-pixel checkerboard has no detail that survives a 10x shrink: Pillow turns it
    // flat grey. A four-tap sample would keep stray black and white pixels.
    let size = 100
    var board = [UInt8]()
    for i in 0..<(size * size) {
      let white: UInt8 = (i % size + i / size) % 2 == 1 ? 255 : 0
      board += [white, white, white]
    }
    let out = PilResize.resize(board, channels: 3, width: size, height: size, outWidth: 10, outHeight: 10)
    XCTAssertEqual(Set(out), [127, 128])
  }

  /// Leaf crops in luma and the server's blur value of each (its floor is 50), so the gate on
  /// the camera lets the same crops through. "Checker" is in focus, "ramp" is not.
  func testLiveQualityViewAgreesWithTheServersBlurGate() {
    let crops: [(checker: Bool, w: Int, h: Int, period: Int, low: Int, high: Int, noise: Int, seed: Int, server: Double)] = [
      (true, 640, 480, 24, 90, 150, 0, 7, 500.888), (true, 901, 673, 40, 100, 132, 0, 7, 103.323),
      (false, 800, 600, 200, 60, 180, 0, 7, 4.253), (false, 960, 720, 240, 60, 180, 11, 7, 36.483),
      (false, 1013, 611, 200, 60, 180, 13, 21, 38.111), (true, 700, 900, 48, 80, 160, 10, 3, 631.753),
      (true, 300, 200, 20, 100, 130, 2, 5, 221.714),
    ]
    for crop in crops {
      var state = crop.seed
      var luma = [UInt8]()
      for y in 0..<crop.h {
        for x in 0..<crop.w {
          let phase = (x + y) % crop.period
          var gray = crop.checker
            ? ((x / crop.period + y / crop.period) % 2 == 0 ? crop.low : crop.high)
            : crop.low + (crop.high - crop.low) * min(phase, crop.period - phase) * 2 / crop.period
          if crop.noise > 0 {
            state = (state * 1_103_515_245 + 12_345) & 0x7fff_ffff
            gray += (state >> 16) % (2 * crop.noise + 1) - crop.noise
          }
          luma.append(UInt8(min(max(gray, 0), 255)))
        }
      }
      let (w, h) = LeafQuality.view(crop.w, crop.h)
      var view = [UInt8](repeating: 0, count: w * h)
      PilResize.plane(luma, stride: crop.w, width: crop.w, height: crop.h, outWidth: w, outHeight: h, into: &view)
      let phone = LeafQuality(view, width: w, height: h, side: min(crop.w, crop.h))
      XCTAssertEqual(phone.variance >= 50, crop.server >= 50)
      XCTAssertEqual(phone.variance, crop.server, accuracy: crop.server * 0.15)
    }
  }

  func testPlaneMatchesTheColourResizeOnAPaddedCrop() {
    let width = 97, height = 61, stride = 113
    let padded = (0..<stride * height).map { UInt8(($0 * 31 + $0 / 7) % 251) }
    let rgb = (0..<height).flatMap { y in (0..<width).flatMap { x in [UInt8](repeating: padded[y * stride + x], count: 3) } }
    var out = [UInt8](repeating: 0, count: 40 * 90)
    PilResize.plane(padded, stride: stride, width: width, height: height, outWidth: 40, outHeight: 90, into: &out)
    let expected = PilResize.resize(rgb, channels: 3, width: width, height: height, outWidth: 40, outHeight: 90)
    XCTAssertEqual(out, (0..<40 * 90).map { expected[$0 * 3] })
  }
}
