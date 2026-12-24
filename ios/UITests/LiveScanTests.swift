import XCTest

final class LiveScanTests: XCTestCase {
  private func launch(admin: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-UITest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    if admin { app.launchArguments.append("-LiveAdmin") }
    app.launch()
    tap(app.tabBars.buttons["Scan"])
    return app
  }

  private func tap(_ element: XCUIElement) {
    XCTAssertTrue(element.waitForExistence(timeout: 8))
    element.tap()
  }

  func testGuestHasNoLiveEntry() {
    let app = launch(admin: false)
    XCTAssertTrue(app.buttons["demoScan"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["openLive"].exists)
  }

  func testCloseWithoutSavingThenFinishReopenAndDelete() {
    let app = launch(admin: true)
    tap(app.buttons["openLive"])
    tap(app.buttons["liveClose"])
    tap(app.tabBars.buttons["Profile"])
    tap(app.buttons["profileMyScans"])
    XCTAssertFalse(app.buttons["liveHistory"].exists)
    tap(app.navigationBars.buttons.firstMatch)
    tap(app.tabBars.buttons["Scan"])
    tap(app.buttons["openLive"])
    tap(app.buttons["liveMetrics"])
    tap(app.buttons["liveFinish"])
    XCTAssertTrue(app.buttons["liveJSON"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["liveShare"].exists)
    let first = app.buttons["liveLeaf0"]
    for _ in 0..<6 where !first.isHittable { app.swipeUp() }
    tap(first)
    tap(app.buttons["liveNext"])
    tap(app.navigationBars.buttons.firstMatch)
    tap(app.buttons["liveDone"])
    tap(app.tabBars.buttons["Profile"])
    tap(app.buttons["profileMyScans"])
    let card = app.descendants(matching: .any)["liveHistory"].firstMatch
    tap(card)
    tap(app.buttons["liveDone"])
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    card.press(forDuration: 1)
    tap(app.alerts.buttons["Delete"])
    XCTAssertTrue(card.waitForNonExistence(timeout: 5))
  }
}
