import Foundation
import XCTest

@testable import PlantCore

@available(macOS 14, *)
final class AquaDownloadTests: XCTestCase {
  @MainActor
  private final class Counter { var runs = 0 }

  @MainActor
  func testInstallsAMissingModelAndReplacesAnOldOne() async {
    let model = AquaDownload(installed: false)
    let first = await model.update {
      XCTAssertTrue(model.busy)
      return .ready(version: "2.7.6")
    }
    XCTAssertTrue(first)
    XCTAssertFalse(model.busy)
    XCTAssertTrue(model.installed)
    XCTAssertEqual(model.version, "2.7.6")
    let second = await model.update { .ready(version: "2.7.7") }
    XCTAssertTrue(second)
    XCTAssertEqual(model.version, "2.7.7")
  }

  @MainActor
  func testAFailedCheckKeepsTheInstalledModel() async {
    let model = AquaDownload(installed: true, version: "2.7.6")
    let done = await model.update { throw URLError(.notConnectedToInternet) }
    XCTAssertFalse(done)
    XCTAssertFalse(model.busy)
    XCTAssertTrue(model.installed)
    XCTAssertEqual(model.version, "2.7.6")
  }

  @MainActor
  func testAWithdrawnModelComesBackOnTheNextRelease() async {
    let model = AquaDownload(installed: true, version: "2.7.6")
    _ = await model.update { .withdrawn }
    XCTAssertFalse(model.installed)
    XCTAssertNil(model.version)
    _ = await model.update { .ready(version: "2.7.7") }
    XCTAssertTrue(model.installed)
  }

  @MainActor
  func testTwoCallersShareOneDownload() async {
    let model = AquaDownload(installed: false)
    let counter = Counter()
    let sync: @MainActor () async throws -> AquaSync = {
      counter.runs += 1
      try await Task.sleep(nanoseconds: 20_000_000)
      return .ready(version: "2.7.6")
    }
    let first = Task { @MainActor in await model.update(using: sync) }
    let second = Task { @MainActor in await model.update(using: sync) }
    let results = [await first.value, await second.value]
    XCTAssertEqual(results, [true, true])
    XCTAssertEqual(counter.runs, 1)
  }

  @MainActor
  func testAFailureIsRetriedUntilItWorks() async {
    let model = AquaDownload(installed: false)
    var attempts = 0
    var pauses = [TimeInterval]()
    await model.keepCurrent(pause: { pauses.append($0) }) {
      attempts += 1
      if attempts < 3 { throw URLError(.timedOut) }
      return .ready(version: "2.7.6")
    }
    XCTAssertTrue(model.installed)
    XCTAssertEqual(attempts, 3)
    XCTAssertEqual(pauses, Array(AquaDownload.retries.prefix(2)))
  }

  @MainActor
  func testAReleaseThatKeepsFailingIsLeftAlone() async {
    let model = AquaDownload(installed: true, version: "2.7.6")
    var attempts = 0
    await model.keepCurrent(pause: { _ in }) {
      attempts += 1
      throw URLError(.badServerResponse)
    }
    XCTAssertEqual(attempts, AquaDownload.retries.count + 1)
    XCTAssertEqual(model.version, "2.7.6")
  }

  @MainActor
  func testLeavingTheAppEndsTheAttempts() async {
    let model = AquaDownload(installed: false)
    var attempts = 0
    await model.keepCurrent(pause: { _ in throw CancellationError() }) {
      attempts += 1
      throw URLError(.timedOut)
    }
    XCTAssertEqual(attempts, 1)
  }

  @MainActor
  func testAnEarlierRemovalNoLongerStopsTheDownload() throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "aqua.removed")
    _ = AquaDownload(installed: false, defaults: defaults)
    XCTAssertNil(defaults.object(forKey: "aqua.removed"))
  }
}
