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
}
