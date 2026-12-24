import SwiftUI

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The analysis flow of the scanner and the result screen. It lives beside `Store` so the
/// rest of the app keeps using `Store.save` and `Store.selected`, but it reports a failure to
/// the caller instead of raising the app-wide alert, so the screen can show a retry card.
extension Store {
  /// Sends the photo for analysis (or runs Aqua on the phone), saves an accepted answer and
  /// opens it. A scan this one replaces (a recheck) hands over its plant link and is deleted
  /// once the new answer is accepted.
  func runScan(
    _ jpeg: Data, family: String = "gamma", local: Bool = false, allowFallback: Bool = true,
    replacing old: Scan? = nil
  ) async throws {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    let result: Diagnosis
    if local {
      result = try await Aqua.predict(jpeg)
    } else {
      guard !demo else { throw APIError.unavailable }
      do {
        let response: Diagnosis = try await API.fetch(
          API.photo(jpeg, locale: locale, family: family))
        result = try response.validated()
      } catch let error as URLError
        where allowFallback && family == "gamma" && Aqua.installed
        && [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost]
          .contains(error.code)
      {
        result = try await Aqua.predict(jpeg)
      }
    }
    try save(result, jpeg: jpeg)
    if let old, let fresh = selected, result.reason == nil, !result.offline {
      replace(old, with: fresh)
    }
  }

  /// The new scan inherits the plant of the old one, then the old scan and its photo go.
  private func replace(_ old: Scan, with fresh: Scan) {
    let removed = update { g in
      if let i = g.scans.firstIndex(where: { $0.id == fresh.id }) {
        g.scans[i].plantID = old.plantID
      }
      g.scans.removeAll { $0.id == old.id }
    }
    if removed {
      removeFiles(of: old)
      if var current = selected, current.id == fresh.id {
        current.plantID = old.plantID
        selected = current
      }
    }
  }

  /// Deletes a scan from this phone, with its photo and the doctor's conversation.
  func deleteScan(_ scan: Scan) {
    if update({ $0.scans.removeAll { $0.id == scan.id } }) {
      removeFiles(of: scan)
      selected = nil
    }
  }

  /// Where the plant doctor keeps its conversation about a scan.
  func doctorFile(_ scan: UUID) -> URL {
    root.appendingPathComponent("doctor", isDirectory: true)
      .appendingPathComponent(scan.uuidString + ".json")
  }

  /// Deletes live scans from this phone, with the doctor's conversations about them.
  func deleteLive(_ ids: [UUID]) async throws {
    for id in ids {
      try await leafArchive.delete(id)
      try? FileManager.default.removeItem(at: doctorFile(id))
    }
    liveChanges += 1
  }

  /// Removes what a deleted scan left on the phone.
  func removeFiles(of scan: Scan) {
    try? FileManager.default.removeItem(at: photo(scan))
    try? FileManager.default.removeItem(at: doctorFile(scan.id))
  }

  /// True when the blur gate would refuse the photo: the same statistic as the server's.
  func looksBlurry(_ jpeg: Data) -> Bool {
    guard !demo, let image = UIImage(data: jpeg)?.cgImage else { return false }
    return (try? Aqua.blurry(image)) ?? false
  }
}

extension Session {
  /// A failed request as the card the screens show, with this member's plan in the text.
  func problem(_ error: Error, _ feature: MeteredFeature = .analysis) -> ScanProblem {
    ScanProblem.make(
      error, feature: feature, member: signedIn, plan: tier.rawValue,
      plansOffered: PlanCatalog.offered)
  }
}

extension ScanText {
  @MainActor func callAsFunction(_ store: Store) -> String { self(store.russian) }
}
