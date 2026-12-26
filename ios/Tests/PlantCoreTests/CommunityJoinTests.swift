import XCTest
@testable import PlantCore

final class CommunityJoinTests: XCTestCase {
  func testGrantAloneDoesNotJoin() {
    var state = CommunityJoinState.offer
    state.refresh(.allowed)
    XCTAssertEqual(state, .offer)
    XCTAssertFalse(CommunityLocationAccess.allowed.isMember(sharing: false))
    state.join(.allowed)
    XCTAssertEqual(state, .joined)
    XCTAssertTrue(CommunityLocationAccess.allowed.isMember(sharing: true))
    for access in [CommunityLocationAccess.undecided, .denied, .restricted] {
      XCTAssertFalse(access.isMember(sharing: true))
    }
  }

  func testPromptAndRepeatedJoinWaitForTheSameAnswer() {
    var state = CommunityJoinState.offer
    state.join(.undecided)
    state.join(.undecided)
    state.refresh(.undecided)
    XCTAssertEqual(state, .waiting)
    state.refresh(.allowed)
    XCTAssertEqual(state, .joined)
  }

  func testDenialAndReturnFromSettings() {
    var state = CommunityJoinState.offer
    state.join(.undecided)
    state.refresh(.denied)
    XCTAssertEqual(state, .settings)
    state.refresh(.denied)
    XCTAssertEqual(state, .settings)
    state.refresh(.allowed)
    XCTAssertEqual(state, .joined)
  }

  func testPriorDenialRestrictionAndCancellation() {
    var state = CommunityJoinState.offer
    state.join(.denied)
    XCTAssertEqual(state, .settings)
    state.refresh(.undecided)
    XCTAssertEqual(state, .offer)
    state.join(.restricted)
    XCTAssertEqual(state, .restricted)
    state.cancel()
    state.refresh(.allowed)
    XCTAssertEqual(state, .offer)
    state.join(.undecided)
    state.cancel()
    state.refresh(.allowed)
    XCTAssertEqual(state, .offer)
  }
}
