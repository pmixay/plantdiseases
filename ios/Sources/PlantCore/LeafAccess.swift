import Foundation

/// Who sees the live scan. It only decides what is worth showing: the server checks every
/// request itself.
struct LeafAccess {
  /// The server lets everyone scan, guests included, and has the models for this phone. The last
  /// known answer outlives the app.
  var open = false
  /// A signed-in staff admin, who also gets the debug panel and the JSON report, and the entry
  /// without the models, to see why they are missing.
  var admin = false
  var scan: Bool { open || admin }

  /// The server keeps the live scan from this person. While the account is being checked a
  /// request goes out without its token, so a refusal says nothing about its owner yet. Nor does
  /// one that met the token of an `owner` who has signed out since.
  static func refused(_ error: Error, owner: String?, account: AccountPhase) -> Bool {
    guard account.settled, account.holds(owner) else { return false }
    switch error {
    case APIError.signInRequired, APIError.server(403, _): return true
    default: return false
    }
  }
}

extension AccountPhase {
  /// False while a stored sign-in waits for its check, or cannot be checked now.
  var settled: Bool {
    switch self {
    case .restoring, .unavailable: return false
    default: return true
    }
  }

  /// Whether a pass may still be shown and sent. A guest's pass has no owner and stays after a
  /// sign-in; a member's pass ends with the member's session, not with a lost connection.
  func holds(_ owner: String?) -> Bool {
    guard let owner, settled else { return true }
    return member?.community_actor_id == owner
  }
}
