import Foundation
import XCTest

@testable import PlantCore

@available(macOS 14, *)
final class AquaDownloadTests: XCTestCase {
  @MainActor
  func testAutomaticAndManualRequestsShareOneInstall() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AquaDownload(installed: false, defaults: defaults)
    try await model.install(automatic: true) {
      XCTAssertTrue(model.fetching)
      try await model.install(automatic: false) {
        XCTFail("Concurrent download")
        return .withdrawn
      }
      return .ready(version: "2.7.6")
    }
    XCTAssertFalse(model.fetching)
    XCTAssertFalse(model.busy)
    XCTAssertTrue(model.installed)
    XCTAssertEqual(model.version, "2.7.6")
    try await model.install(automatic: false) {
      XCTFail("A manual request does not update")
      return .withdrawn
    }
  }

  @MainActor
  func testAutomaticRunsUpdateAnInstalledModelQuietly() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AquaDownload(installed: true, version: "2.7.6", defaults: defaults)
    try await model.install(automatic: true) {
      XCTAssertFalse(model.fetching, "An update check shows no download")
      XCTAssertTrue(model.busy)
      return .ready(version: "2.7.7")
    }
    XCTAssertTrue(model.installed)
    XCTAssertEqual(model.version, "2.7.7")
    // A failed check keeps the installed model.
    do {
      try await model.install(automatic: true) { throw URLError(.notConnectedToInternet) }
      XCTFail("Expected the error")
    } catch URLError.notConnectedToInternet {}
    XCTAssertTrue(model.installed)
    XCTAssertEqual(model.version, "2.7.7")
  }

  @MainActor
  func testAWithdrawnModelComesBackOnTheNextRelease() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AquaDownload(installed: true, version: "2.7.6", defaults: defaults)
    try await model.install(automatic: true) { .withdrawn }
    XCTAssertFalse(model.installed)
    XCTAssertNil(model.version)
    // The server withdrew it, the user did not remove it: the next run installs again.
    try await model.install(automatic: true) { .ready(version: "2.7.7") }
    XCTAssertTrue(model.installed)
  }

  @MainActor
  func testRetryAndExplicitRemovalAcrossLaunches() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AquaDownload(installed: false, defaults: defaults)
    do {
      try await model.install(automatic: true) { throw URLError(.timedOut) }
      XCTFail("Expected a timeout")
    } catch URLError.timedOut {}
    XCTAssertFalse(model.fetching)
    XCTAssertFalse(model.installed)
    try await model.install(automatic: true) { .ready(version: "2.7.6") }
    XCTAssertTrue(model.installed)
    XCTAssertThrowsError(try model.remove { throw CocoaError(.fileWriteNoPermission) })
    XCTAssertTrue(model.installed)
    try model.remove {}
    XCTAssertFalse(model.installed)
    XCTAssertNil(model.version)
    let relaunched = AquaDownload(installed: false, defaults: defaults)
    try await relaunched.install(automatic: true) {
      XCTFail("User removed Aqua")
      return .withdrawn
    }
    try await relaunched.install(automatic: false) { .ready(version: "2.7.6") }
    XCTAssertTrue(relaunched.installed)
    let missing = AquaDownload(installed: false, defaults: defaults)
    try await missing.install(automatic: true) { .ready(version: "2.7.6") }
    XCTAssertTrue(missing.installed)
  }
}
