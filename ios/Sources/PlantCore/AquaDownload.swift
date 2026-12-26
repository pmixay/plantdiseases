import Foundation
import Observation

/// What a check against the server's Aqua manifest left on the phone.
enum AquaSync: Equatable {
  /// This model version is installed: just downloaded, or already the server's.
  case ready(version: String)
  /// The server offers no Aqua model (`available: false`), so the installed one was removed.
  case withdrawn
}

/// Keeps the phone's Aqua the server's: installs a missing model and replaces an outdated
/// one, with nothing for the person to do. Runs at launch, on return to the front and when
/// the network comes back.
@available(macOS 14, *)
@MainActor
@Observable
final class AquaDownload {
  /// Seconds before each new attempt while the app stays open and online. The list ends, so
  /// a release that keeps failing its checks is not downloaded over and over.
  static let retries: [TimeInterval] = [30, 120, 600]

  private(set) var installed: Bool
  private(set) var version: String?
  /// A check or a download is running.
  private(set) var busy = false
  @ObservationIgnored private var running: Task<Bool, Never>?

  init(installed: Bool, version: String? = nil, defaults: UserDefaults = .standard) {
    self.installed = installed
    self.version = installed ? version : nil
    // Earlier versions had a Remove button that also stopped the automatic download.
    defaults.removeObject(forKey: "aqua.removed")
  }

  /// One check and, if needed, one download. False when it failed; an installed model stays.
  /// A second caller waits for the first. The transfer outlives a cancelled caller.
  func update(using sync: @escaping @MainActor () async throws -> AquaSync) async -> Bool {
    if let running { return await running.value }
    busy = true
    let task = Task { @MainActor () -> Bool in
      defer {
        busy = false
        running = nil
      }
      do {
        switch try await sync() {
        case .ready(let version):
          installed = true
          self.version = version
        case .withdrawn:
          installed = false
          version = nil
        }
        return true
      } catch {
        return false
      }
    }
    running = task
    return await task.value
  }

  /// Updates, and tries again after a failure. `pause` throws when the app left the front or
  /// lost the network, which ends the attempts until the next start.
  func keepCurrent(
    pause: (TimeInterval) async throws -> Void,
    using sync: @escaping @MainActor () async throws -> AquaSync
  ) async {
    for delay in Self.retries {
      if await update(using: sync) { return }
      do { try await pause(delay) } catch { return }
    }
    _ = await update(using: sync)
  }
}
