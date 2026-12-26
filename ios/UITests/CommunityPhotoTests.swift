import SwiftUI
import UIKit
import XCTest

final class CommunityPhotoTests: XCTestCase {
  /// Measure the same SwiftUI view used when AsyncImage succeeds, without a network request.
  @MainActor
  func testFilledPhotoKeepsTheProposedSize() throws {
    let slots = [
      CGSize(width: 326, height: 184),  // feed
      CGSize(width: 296, height: 240),  // single photo
      CGSize(width: 88, height: 88),    // reply
      CGSize(width: 160, height: 96),   // similar scan
      CGSize(width: 32, height: 32),    // avatar
    ]
    for size in [CGSize(width: 480, height: 120), CGSize(width: 120, height: 480)] {
      let source = UIGraphicsImageRenderer(size: size).image { context in
        UIColor.green.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
      let renderer = ImageRenderer(content: Image(uiImage: source).filledPhoto())
      for slot in slots {
        renderer.proposedSize = ProposedViewSize(width: slot.width, height: slot.height)
        let rendered = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(rendered.size, slot, "Photo \(size) in \(slot)")
      }
    }
  }
}
