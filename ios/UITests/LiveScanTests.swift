import XCTest

final class LiveScanTests: XCTestCase {
  private func launch(admin: Bool, tab: String = "Scan", slowName: Bool = false) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-UITest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    if admin { app.launchArguments.append("-LiveAdmin") }
    if slowName { app.launchArguments.append("-SlowPlantName") }
    app.launch()
    tap(app.tabBars.buttons[tab])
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

  func testPlantScanJoinsItsPlant() {
    let app = launch(admin: true, tab: "Garden")
    tap(app.buttons["addPlant"])
    let name = app.textFields["plantName"]
    tap(name)
    name.typeText("Monstera\n")
    tap(app.buttons["savePlant"])
    tap(app.buttons["plantOpenLive"])
    tap(app.buttons["liveFinish"])
    let garden = app.buttons["liveGarden"]
    XCTAssertTrue(garden.waitForExistence(timeout: 8))
    XCTAssertEqual(garden.label, "In garden")
    tap(app.buttons["liveDone"])
    XCTAssertTrue(app.buttons["plantLive"].waitForExistence(timeout: 5))
  }

  func testVerdictDoesNotWaitForThePlantName() {
    let app = launch(admin: true, slowName: true)
    tap(app.buttons["openLive"])
    tap(app.buttons["liveFinish"])
    let waiting = app.staticTexts["livePlantWait"]
    XCTAssertTrue(waiting.waitForExistence(timeout: 8))
    XCTAssertTrue(app.descendants(matching: .any)["liveVerdict"].firstMatch.exists)
    XCTAssertTrue(waiting.waitForNonExistence(timeout: 15))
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
    XCTAssertTrue(app.buttons["liveDoctor"].exists)
    XCTAssertTrue(app.buttons["liveGarden"].exists)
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
