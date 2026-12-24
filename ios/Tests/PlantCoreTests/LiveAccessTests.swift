import XCTest

@testable import PlantCore

/// Who sees the live scan (Android's `LiveScanGateTest`), and the server's switch.
@MainActor
final class LiveAccessTests: XCTestCase {
  private var now = Date(timeIntervalSince1970: 1_000_000)
  private lazy var gate = LiveScanGate { [self] in now }
  private let admin = ModerationStaff(available: true, roles: [ModerationRole(role: "admin")])
  private let moderator = ModerationStaff(
    available: true, roles: [ModerationRole(role: "moderator"), ModerationRole(role: "expert")])

  private func identity(_ phase: AccountPhase) -> LiveIdentity {
    var identity = LiveIdentity()
    identity.update(phase)
    return identity
  }

  private func member(_ actor: String = "first") -> LiveIdentity {
    identity(.member(AccountProfile(nickname: "Fern", community_actor_id: actor)))
  }

  private func shows(_ identity: LiveIdentity, _ lookup: () throws -> ModerationStaff) async
    -> Bool?
  {
    await gate.access(open: false, identity: identity) { try lookup() }?.canScan
  }

  private func noLookup() throws -> ModerationStaff {
    XCTFail("no role is needed here")
    throw APIError.invalid
  }

  func testAnOpenServerShowsTheEntryToEveryoneWithoutARoleLookup() async {
    for identity in [identity(.guest), identity(.restoring), member()] {
      let access = await gate.access(open: true, identity: identity) { try self.noLookup() }
      XCTAssertEqual(access?.canScan, true)
    }
    let guest = await shows(identity(.guest), noLookup)
    XCTAssertEqual(guest, false)
    let offline = await shows(identity(.unavailable), noLookup)
    XCTAssertEqual(offline, false)
  }

  func testStaffToolsNeedAnAdminAlsoWhenTheScanIsOpen() {
    var away = admin
    away.available = false
    for open in [true, false] {
      XCTAssertFalse(LiveAccess(open: open).staffTools)
      XCTAssertFalse(LiveAccess(open: open, staff: moderator).staffTools)
      XCTAssertFalse(LiveAccess(open: open, staff: away).staffTools)
      XCTAssertTrue(LiveAccess(open: open, staff: admin).staffTools)
      XCTAssertTrue(LiveAccess(open: open, staff: admin).canScan)
      XCTAssertEqual(LiveAccess(open: open, staff: moderator).canScan, open)
      XCTAssertEqual(LiveAccess(open: open).canScan, open)
    }
  }

  /// A closed server answers 401 while the stored account is still being restored.
  func testNothingIsDecidedAboutAStaffAdminBeforeTheAccountIsBack() async {
    let early = await shows(identity(.restoring), noLookup)
    XCTAssertNil(early)
    let refusal = APIError.signInRequired
    XCTAssertFalse(LiveAccess.refused(refusal, identity: identity(.restoring)))
    XCTAssertTrue(LiveAccess.refused(refusal, identity: identity(.guest)))
    XCTAssertTrue(LiveAccess.refused(APIError.server(403), identity: member()))
    XCTAssertFalse(LiveAccess.refused(APIError.server(500), identity: member()))
    let later = await shows(member()) { self.admin }
    XCTAssertEqual(later, true)
  }

  func testFailuresAndOtherStaffStayHidden() async {
    var away = admin
    away.available = false
    for staff in [nil, away, ModerationStaff(available: true), moderator] {
      let shown = await shows(member()) {
        guard let staff else { throw APIError.unavailable }
        return staff
      }
      XCTAssertEqual(shown, false)
    }
  }

  func testOnlyAPositiveAnswerIsKeptForFiveMinutesPerMember() async {
    var shown = await shows(member()) { self.admin }
    XCTAssertEqual(shown, true)
    now += 299
    shown = await shows(member(), noLookup)
    XCTAssertEqual(shown, true)
    now += 1
    shown = await shows(member()) { ModerationStaff() }
    XCTAssertEqual(shown, false)
    shown = await shows(member()) { self.admin }
    XCTAssertEqual(shown, true)
    shown = await shows(member("second")) { ModerationStaff() }
    XCTAssertEqual(shown, false)
    // Signing out forgets the answer too.
    shown = await shows(member()) { self.admin }
    XCTAssertEqual(shown, true)
    shown = await shows(identity(.guest), noLookup)
    XCTAssertEqual(shown, false)
    shown = await shows(member()) { throw APIError.unavailable }
    XCTAssertEqual(shown, false)
  }

  func testACancelledLookupCannotShowTheEntryOrWarmTheCache() async {
    let task = Task { await gate.access(open: false, identity: member()) { self.admin } }
    task.cancel()
    let cancelled = await task.value
    XCTAssertEqual(cancelled?.canScan, false)
    let shown = await shows(member()) { ModerationStaff() }
    XCTAssertEqual(shown, false)
  }

  func testTheServerSaysForWhomTheLiveScanIsOpen() throws {
    func open(_ json: String) throws -> Bool {
      try JSONDecoder().decode(
        Capabilities.self, from: Data(#"{"families":[]\#(json)}"#.utf8)
      ).liveScanOpen
    }
    XCTAssertTrue(try open(#","live_scan":{"available":true,"access":"all"}"#))
    XCTAssertFalse(try open(#","live_scan":{"available":false,"access":"all"}"#))
    XCTAssertFalse(try open(#","live_scan":{"available":true,"access":"admin"}"#))
    XCTAssertFalse(try open(#","live_scan":{}"#))
    XCTAssertFalse(try open(""))
  }
}
