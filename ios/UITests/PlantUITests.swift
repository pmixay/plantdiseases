import XCTest

final class PlantUITests: XCTestCase {
  func testGuestGarden() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-UITest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    func screenshot(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func tap(_ element: XCUIElement) {
      XCTAssertTrue(element.waitForExistence(timeout: 10), element.description)
      element.tap()
    }
    tap(app.buttons["symptoms"])
    XCTAssertFalse(app.buttons["submitSymptoms"].isEnabled)
    tap(app.buttons["part.leaves"])
    if !app.buttons["symptom.spots"].isHittable { app.swipeUp() }
    tap(app.buttons["symptom.spots"])
    XCTAssertTrue(app.buttons["submitSymptoms"].isEnabled)
    screenshot("Symptoms")
    // A pushed screen has no tab bar, as on Android: back to the tab first.
    tap(app.navigationBars.buttons.firstMatch)
    tap(app.tabBars.buttons["Scan"])
    tap(app.buttons["demoScan"])
    XCTAssertTrue(app.descendants(matching: .any)["verdict"].waitForExistence(timeout: 5))
    screenshot("Diagnosis")
    tap(app.buttons["assign"])
    // An empty garden goes straight to the create sheet, as on Android; the name comes
    // suggested from the scan, so it is cleared first.
    let name = app.textFields["plantName"]
    tap(name)
    let suggested = (name.value as? String) ?? ""
    name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: suggested.count))
    name.typeText("Florence\n")
    tap(app.buttons["savePlant"])
    // Saving stays on the result, as on Android.
    tap(app.buttons["done"])
    tap(app.tabBars.buttons["Garden"])
    // Plants live in rooms: a plant without one is in the unassigned bucket.
    tap(app.descendants(matching: .any)["room.unassigned"].firstMatch)
    XCTAssertTrue(app.descendants(matching: .any)["plant.Florence"].waitForExistence(timeout: 8))
    screenshot("Garden")
    tap(app.navigationBars.buttons.firstMatch)
    tap(app.buttons["calendar"])
    XCTAssertTrue(app.navigationBars["Care calendar"].waitForExistence(timeout: 5))
    screenshot("Calendar")
    tap(app.navigationBars.buttons.firstMatch)
    tap(app.tabBars.buttons["Profile"])
    tap(app.buttons["Русский"])
    XCTAssertTrue(app.tabBars.buttons["Сад"].waitForExistence(timeout: 5))
    screenshot("Profile-RU")
    tap(app.buttons["English"])
  }
}

extension PlantUITests {
  func testResultActions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    func check(
      _ state: String, _ title: String, garden: Bool, frontier: Bool? = nil, upgrade: Bool = false
    ) {
      app.launchArguments = [
        "-UITest", "-" + state, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ]
      if frontier == true { app.launchArguments.append("-frontier") }
      app.launch()
      defer { app.terminate() }
      XCTAssertTrue(app.tabBars.buttons["Scan"].waitForExistence(timeout: 10))
      app.tabBars.buttons["Scan"].tap()
      app.buttons["demoScan"].tap()
      let verdict = app.descendants(matching: .any)["verdict"].firstMatch
      XCTAssertTrue(verdict.waitForExistence(timeout: 8))
      XCTAssertTrue(verdict.label.contains(title), verdict.label)
      XCTAssertEqual(app.buttons["assign"].exists, garden)
      XCTAssertEqual(app.buttons["improve"].exists, upgrade)
      XCTAssertEqual(app.buttons["frontier"].exists, frontier != nil)
      if let frontier {
        XCTAssertEqual(app.buttons["frontier"].isEnabled, frontier)
        XCTAssertEqual(
          app.descendants(matching: .any)["frontierUnavailable"].exists, !frontier)
      }
      if !garden && !upgrade {
        XCTAssertFalse(app.descendants(matching: .any)["carePlan"].exists)
        XCTAssertFalse(app.staticTexts["Keep the foliage dry."].exists)
      }
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = state + (frontier == true ? "-available" : "")
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    check("healthy", "Healthy", garden: true)
    check("nonplant", "Not a plant", garden: false)
    check("blur", "Inconclusive scan", garden: false)
    check("ood", "Inconclusive scan", garden: false, frontier: false)
    check("offline", "Leaf spot", garden: false, upgrade: true)
    check("uncertain", "Leaf spot", garden: true, frontier: false)
    check("uncertain", "Leaf spot", garden: true, frontier: true)
  }
}

extension PlantUITests {
  /// The first-launch pages, which demo mode shows only when asked: the product preview,
  /// the privacy page with its policy, then the tabs.
  func testFirstLaunch() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-UITest", "-FirstLaunch", "-introPreviewSeen", "NO",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launch()
    func screenshot(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "First-" + name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func tap(_ element: XCUIElement) {
      XCTAssertTrue(element.waitForExistence(timeout: 10), element.description)
      element.tap()
    }
    XCTAssertTrue(app.buttons["introContinue"].waitForExistence(timeout: 10))
    screenshot("Preview")
    tap(app.buttons["introAudio"])
    tap(app.buttons["introContinue"])
    screenshot("Scanner")
    tap(app.buttons["introGallery"])
    tap(app.buttons["introFlash"])
    tap(app.buttons["introCapture"])
    tap(app.buttons["introContinue"])
    tap(app.buttons["introQuestion2"])
    tap(app.buttons["introContinue"])
    screenshot("Doctor")
    tap(app.buttons["introBack"])
    XCTAssertTrue(app.buttons["introQuestion2"].waitForExistence(timeout: 8))
    tap(app.buttons["introContinue"])
    tap(app.buttons["introContinue"])
    tap(app.buttons["introStudy"])
    tap(app.buttons["introContinue"])
    tap(app.buttons["introRoomCard"])
    screenshot("Garden")
    tap(app.buttons["introContinue"])
    tap(app.buttons["introKindTip"])
    tap(app.buttons["introExtraPhoto"])
    let topic = app.buttons["introTopic"]
    if !topic.isHittable { app.swipeUp() }
    tap(topic)
    tap(app.buttons["Pests"])
    screenshot("Draft")
    tap(app.buttons["introContinue"])
    let more = app.buttons["introMore"]
    if !more.isHittable { app.swipeUp() }
    tap(more)
    screenshot("Community")
    tap(app.buttons["introContinue"])
    XCTAssertTrue(app.buttons["start"].waitForExistence(timeout: 8))
    screenshot("Privacy")
    if !app.buttons["privacyPolicy"].isHittable { app.swipeUp() }
    tap(app.buttons["privacyPolicy"])
    XCTAssertTrue(app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 8))
    screenshot("Policy")
    tap(app.navigationBars.buttons.firstMatch)
    tap(app.buttons["start"])
    XCTAssertTrue(app.descendants(matching: .any)["homeGreeting"].waitForExistence(timeout: 8))
  }

  func testFirstLaunchSkip() {
    let app = XCUIApplication()
    app.launchArguments = [
      "-UITest", "-FirstLaunch", "-introPreviewSeen", "NO",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["introSkip"].waitForExistence(timeout: 10))
    app.buttons["introSkip"].tap()
    XCTAssertTrue(app.buttons["start"].waitForExistence(timeout: 8))
  }

  /// Opens every tab and the main screens behind them and keeps a picture of each. Demo
  /// mode has no network and no account, so this proves only that the screens build, lay
  /// out and survive being opened: what they do with real data needs a phone.
  func testTour() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-UITest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    func screenshot(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "Tour-" + name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func tap(_ element: XCUIElement) {
      XCTAssertTrue(element.waitForExistence(timeout: 10), element.description)
      element.tap()
    }
    func back() { tap(app.navigationBars.buttons.firstMatch) }
    func title(_ name: String) {
      XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), name)
    }

    // Home draws its own header, as Android's tabs do: there is no navigation bar title.
    XCTAssertTrue(app.descendants(matching: .any)["homeGreeting"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["notifications"].exists)
    XCTAssertTrue(app.buttons["homeScan"].exists)
    screenshot("Home")
    app.swipeUp()
    screenshot("Home-carousels")
    app.swipeDown()
    tap(app.buttons["guide"])
    XCTAssertTrue(app.textFields["guideSearch"].waitForExistence(timeout: 8))
    screenshot("Guide")
    back()

    tap(app.tabBars.buttons["Community"])
    XCTAssertTrue(app.buttons["forumSearch"].waitForExistence(timeout: 8), "Community")
    screenshot("Community")

    tap(app.tabBars.buttons["Scan"])
    // The scan tab is the camera page with no title bar, as on Android: its shutter is there.
    XCTAssertTrue(app.buttons["camera"].waitForExistence(timeout: 8))
    screenshot("Scan")

    tap(app.tabBars.buttons["Garden"])
    // The Garden tab has a plain page header, not a navigation bar title.
    XCTAssertTrue(app.staticTexts["My Garden"].waitForExistence(timeout: 8))
    screenshot("Garden-empty")
    tap(app.buttons["addPlant"])
    let name = app.textFields["plantName"]
    tap(name)
    name.typeText("Monstera\n")
    screenshot("Plant-editor")
    tap(app.buttons["savePlant"])
    // A new plant opens in its room, with its own page on top, as on Android.
    title("Monstera")
    screenshot("Plant")
    // Overview now ends with the scan timeline and the journal; the moon has its own tab.
    app.swipeUp()
    screenshot("Plant-overview")
    app.swipeDown()
    app.swipeDown()
    tap(app.buttons["Lunar"].firstMatch)
    screenshot("Plant-moon")
    // Out of the plant and out of its room: the tab bar is back on the Garden tab.
    back()
    back()

    tap(app.tabBars.buttons["Profile"])
    XCTAssertTrue(app.staticTexts["profileTitle"].waitForExistence(timeout: 8))
    screenshot("Profile")
    // Plans are hidden while Android's ProUi.ENABLED is false: no card to open.
    if app.buttons["seePlans"].exists {
      tap(app.buttons["seePlans"])
      XCTAssertTrue(app.staticTexts["plansStatus"].waitForExistence(timeout: 8))
      screenshot("Plans")
      back()
    }
    // A guest's member-only action opens the quick sign-in sheet in place.
    if !app.buttons["profileAchievements"].isHittable { app.swipeUp() }
    tap(app.buttons["profileAchievements"])
    XCTAssertTrue(app.staticTexts["quickSignInTitle"].waitForExistence(timeout: 8))
    screenshot("Quick-sign-in")
    app.swipeDown(velocity: .fast)
    // The account screen: the account disclosure first (with the community rules), then the
    // email form. Demo mode forgets the acceptance, so every run starts at the disclosure.
    if !app.buttons["profileSignIn"].isHittable { app.swipeDown() }
    tap(app.buttons["profileSignIn"])
    title("Account")
    tap(app.buttons["emailSignIn"])
    XCTAssertTrue(app.buttons["disclosureAccept"].waitForExistence(timeout: 8))
    screenshot("Sign-in-disclosure")
    tap(app.buttons["disclosureRules"])
    XCTAssertTrue(app.staticTexts["What belongs here"].waitForExistence(timeout: 8))
    screenshot("Rules")
    tap(app.buttons["rulesClose"])
    if !app.buttons["disclosureAccept"].isHittable { app.swipeUp() }
    tap(app.buttons["disclosureAccept"])
    XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 8))
    screenshot("Sign-in")
  }
}

extension PlantUITests {
  /// The screens behind the main ones, each opened and photographed: Home's tools and
  /// notification centre, the community's filters, search and map, the plant doctor on a
  /// result, my scans, and the plant page's tabs and reminder sheet. Demo mode: no network
  /// and no account, so lists are empty and nothing is sent.
  func testTourMore() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-UITest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    func screenshot(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "More-" + name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    func tap(_ element: XCUIElement) {
      XCTAssertTrue(element.waitForExistence(timeout: 10), element.description)
      element.tap()
    }
    func back() { tap(app.navigationBars.buttons.firstMatch) }
    func seen(_ id: String) {
      XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 8), id)
    }

    tap(app.buttons["notifications"])
    seen("notificationsEmpty")
    screenshot("Notifications")
    back()
    tap(app.buttons["waterCalculator"])
    seen("waterAmount")
    screenshot("Water-calculator")
    back()
    tap(app.buttons["lightMeter"])
    seen("lightLux")
    screenshot("Light-meter")
    back()

    tap(app.tabBars.buttons["Community"])
    tap(app.buttons["forumFilters"])
    seen("forumFiltersApply")
    screenshot("Community-filters")
    tap(app.buttons["sheetClose"])
    tap(app.buttons["forumSearch"])
    seen("forumSearchField")
    screenshot("Community-search")
    back()
    tap(app.buttons["communityMore"])
    // A menu row is a button on some systems and a cell on others: its name is what counts.
    tap(
      app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Community map")).firstMatch)
    XCTAssertTrue(app.navigationBars["Community map"].waitForExistence(timeout: 8))
    // The map is for members: a guest is asked to join first, and declining leaves the
    // map, as on Android.
    tap(app.buttons["communityJoin"])
    XCTAssertTrue(app.buttons["locationSettings"].waitForExistence(timeout: 8))
    screenshot("Community-map")
    if !app.buttons["communityJoinCancel"].isHittable { app.swipeUp() }
    tap(app.buttons["communityJoinCancel"])
    XCTAssertTrue(app.buttons["communityMore"].waitForExistence(timeout: 8))

    tap(app.tabBars.buttons["Scan"])
    tap(app.buttons["demoScan"])
    seen("verdict")
    tap(app.buttons["askDoctor"])
    seen("doctorInput")
    screenshot("Doctor")
    tap(app.buttons["doctorClose"])
    tap(app.buttons["assign"])
    let name = app.textFields["plantName"]
    tap(name)
    let suggested = (name.value as? String) ?? ""
    name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: suggested.count))
    name.typeText("Aloe\n")
    tap(app.buttons["savePlant"])
    tap(app.buttons["done"])

    tap(app.tabBars.buttons["Profile"])
    tap(app.buttons["profileMyScans"])
    XCTAssertTrue(app.navigationBars["My scans"].waitForExistence(timeout: 8))
    screenshot("My-scans")
    back()

    tap(app.tabBars.buttons["Garden"])
    tap(app.descendants(matching: .any)["room.unassigned"].firstMatch)
    tap(app.descendants(matching: .any)["plant.Aloe"].firstMatch)
    tap(app.buttons["Care"].firstMatch)
    screenshot("Plant-tab-care")
    tap(app.buttons["Lunar"].firstMatch)
    screenshot("Plant-tab-lunar")
    tap(app.buttons["Gallery"].firstMatch)
    screenshot("Plant-tab-gallery")
    tap(app.buttons["plantMore"])
    tap(app.buttons["Reminders"].firstMatch)
    seen("reminderAdd")
    screenshot("Reminders")
  }
}
