import XCTest
@testable import PlantCore

final class GuidedTourStateTests: XCTestCase {
  func testPathAndProgress() {
    var tour = GuidedTourState()
    let progress = [0, 1, 1, 2, 2, 3, 3, 4, 5]
    for (index, page) in GuidedTourState.Page.allCases.enumerated() {
      XCTAssertEqual(tour.page, page)
      XCTAssertEqual(tour.page.progress, progress[index])
      XCTAssertEqual(tour.next(), index < progress.count - 1)
    }
    XCTAssertEqual(tour.page, .thread)
    for page in GuidedTourState.Page.allCases.dropLast().reversed() {
      tour.back()
      XCTAssertEqual(tour.page, page)
    }
    tour.back()
    XCTAssertEqual(tour.page, .welcome)
  }

  func testChoicesSurviveBackAndReset() {
    var tour = GuidedTourState()
    tour.alternate = true
    tour.water = true
    tour.study = true
    tour.gardenOpen = true
    tour.tip = true
    tour.topic = .pests
    tour.condition = "leaf_spot"
    tour.extraPhoto = true
    tour.secondReply = true
    tour.page = .thread
    let original = tour
    tour.back()
    XCTAssertTrue(tour.next())
    XCTAssertEqual(tour, original)
    tour = GuidedTourState()
    XCTAssertEqual(tour.page, .welcome)
    XCTAssertFalse(tour.extraPhoto)
    XCTAssertNil(tour.condition)
  }
}
