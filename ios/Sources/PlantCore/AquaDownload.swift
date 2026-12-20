import Foundation
import Observation

/// What a check against the server's Aqua manifest left on the phone.
enum AquaSync: Equatable {
  /// This model version is installed: just downloaded, or already the server's.
  case ready(version: String)
  /// The server offers no Aqua model (`available: false`), so the installed one was removed.
  case withdrawn
}

/// Shared by the launch task, connectivity changes and Profile. A deliberate removal
/// survives relaunches, but a failed automatic download can be retried. An installed model
/// is checked again on every automatic run, so a new server release replaces it.
@available(macOS 14, *)
@MainActor
@Observable
final class AquaDownload {
  private static let removedKey = "aqua.removed"
  private let defaults: UserDefaults
  private(set) var installed: Bool
  private(set) var version: String?
  /// A download the user can see: nothing is installed yet.
  private(set) var fetching = false
  /// Any check or download is running, including the quiet update check.
  private(set) var busy = false

  init(installed: Bool, version: String? = nil, defaults: UserDefaults = .standard) {
    self.installed = installed
    self.version = installed ? version : nil
    self.defaults = defaults
  }

  /// `automatic`: launch and reconnects. They install a missing model unless the user
  /// removed it, and update an installed one. A manual request only installs.
  func install(automatic: Bool, using sync: () async throws -> AquaSync) async throws {
    guard !busy else { return }
    if automatic && defaults.bool(forKey: Self.removedKey) { return }
    if installed && !automatic { return }
    busy = true
    fetching = !installed
    defer {
      busy = false
      fetching = false
    }
    switch try await sync() {
    case .ready(let version):
      defaults.removeObject(forKey: Self.removedKey)
      installed = true
      self.version = version
    case .withdrawn:
      installed = false
      version = nil
    }
  }

  func remove(using delete: () throws -> Void) throws {
    guard installed, !busy else { return }
    try delete()
    defaults.set(true, forKey: Self.removedKey)
    installed = false
    version = nil
  }
}
