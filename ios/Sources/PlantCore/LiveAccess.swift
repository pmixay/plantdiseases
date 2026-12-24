import Foundation

/// Who sees which part of the live scan (Android's `LiveAccess`). It only keeps controls that
/// cannot work off the screen: the server checks every request itself.
struct LiveAccess: Equatable {
  /// The server lets everyone scan, guests included (`Capabilities.liveScanOpen`). The app keeps
  /// the last known answer, so that the entry does not blink and works offline.
  let open: Bool
  var staff: ModerationStaff?

  /// The debug panel and the JSON report.
  var staffTools: Bool { staff?.available == true && staff?.isAdmin == true }
  /// The entry on the camera screen, and the scan screen behind it.
  var canScan: Bool { open || staffTools }

  /// The server keeps the live scan closed for this person: the scan screen says so and offers
  /// no other try. While the account is being restored a request goes out without its token,
  /// so a 401 says nothing about a staff admin yet.
  static func refused(_ error: Error, identity: LiveIdentity) -> Bool {
    LiveModelSync.notAllowed(error) && identity.phase != .restoring
  }
}

/// Decides about the entry on the camera screen (Android's `LiveScanGate`). Only the entry uses
/// the kept answer: the scan screen always asks for the role again.
@MainActor
final class LiveScanGate {
  /// How long a staff admin's answer counts.
  static let cache: TimeInterval = 5 * 60
  private let clock: () -> Date
  private var allowed: (member: String, staff: ModerationStaff, until: Date)?

  init(clock: @escaping () -> Date = Date.init) { self.clock = clock }

  /// An open server needs no role. While it is closed the entry is for staff admins only.
  /// `lookup` is `GET /community/admin/me`. Nil while the account is still being restored: keep
  /// the entry hidden and ask again when the account state changes.
  func access(
    open: Bool, identity: LiveIdentity, lookup: () async throws -> ModerationStaff
  ) async -> LiveAccess? {
    if open { return LiveAccess(open: true) }
    let closed = LiveAccess(open: false)
    if identity.phase == .restoring { return nil }
    if let allowed, allowed.member != identity.member || clock() >= allowed.until {
      self.allowed = nil
    }
    guard let member = identity.member else { return closed }
    if let allowed { return LiveAccess(open: false, staff: allowed.staff) }
    guard let staff = try? await lookup(), !Task.isCancelled else { return closed }
    let access = LiveAccess(open: false, staff: staff)
    guard access.canScan else { return closed }
    allowed = (member, staff, clock().addingTimeInterval(Self.cache))
    return access
  }
}
