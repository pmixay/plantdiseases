import Foundation
import XCTest

@testable import PlantCore

final class GuideCatalogTests: XCTestCase {
  func testEveryArticleHasItsTextsAndIconOnAndroid() throws {
    let s = try GeneratedResources.strings()
    let images = try GeneratedResources.names("imageset")
    XCTAssertEqual(GuideCatalog.articles.count, 26)
    XCTAssertEqual(Set(GuideCatalog.articles.map(\.id)).count, 26)
    for article in GuideCatalog.articles {
      for name in [article.titleName, article.descriptionName, article.contentName] {
        XCTAssertTrue(s.hasString(name), name)
        XCTAssertFalse(s.text(name, russian: true).isEmpty, name)
      }
      XCTAssertTrue(images.contains(article.icon), article.icon)
    }
  }

  func testArticlesMatchAndroidProvider() throws {
    // Every article id of GuideDataProvider, in its order.
    let source = try String(
      contentsOf: GeneratedResources.root.appendingPathComponent(
        "android/app/src/main/java/com/plantdiseases/app/data/GuideDataProvider.kt"),
      encoding: .utf8)
    let regex = try NSRegularExpression(pattern: "id = \"(\\w+)\"")
    let ids = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).map {
      String(source[Range($0.range(at: 1), in: source)!])
    }
    XCTAssertEqual(ids, GuideCatalog.articles.map(\.id))
    // Home's carousels open `GuideTopicView(topic: GuideTopic(id:))` with a class key or
    // with any of Android's guide ids: every one of them finds its article.
    for id in ids {
      XCTAssertEqual(GuideCatalog.article(forClass: GuideTopic(id: id).id)?.id, id)
    }
  }

  func testTabsAndClassKeys() {
    XCTAssertEqual(GuideCatalog.articles(in: .help).map(\.id), ["understanding_results"])
    XCTAssertEqual(GuideCatalog.articles(in: .watering).map(\.id), ["watering_basics", "humidity_guide"])
    XCTAssertEqual(GuideCatalog.articles(in: .diseases).first?.id, "powdery_mildew")
    XCTAssertEqual(GuideCatalog.article(forClass: "gray_mold_botrytis")?.id, "botrytis")
    XCTAssertEqual(GuideCatalog.article(forClass: " Pests ")?.id, "pests")
    XCTAssertEqual(GuideCatalog.article(forClass: "scale")?.id, "scale_insects")
    XCTAssertEqual(GuideCatalog.article(forClass: "light_guide")?.id, "light_guide")
    XCTAssertNil(GuideCatalog.article(forClass: "not_a_plant"))
    XCTAssertNil(GuideCatalog.article(forClass: nil))
    for key in Diagnosis.labels where key != "not_a_plant" {
      XCTAssertNotNil(GuideCatalog.article(forClass: key), key)
    }
    XCTAssertEqual(GuideCatalog.bundledPhoto("botrytis"), "gray_mold_botrytis.jpg")
    XCTAssertNil(GuideCatalog.bundledPhoto("rust"))
    let root = URL(string: "https://example.org/api/")!
    XCTAssertEqual(
      GuideCatalog.photoURL("rust", root: root)?.absoluteString, "https://example.org/api/guide/photo/rust")
    XCTAssertNil(GuideCatalog.photoURL("repotting", root: root))
  }

  func testPhotoIDsMatchServerFolder() throws {
    let folder = GeneratedResources.root.appendingPathComponent("server/static/guide")
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { $0.hasSuffix(".png") }.map { String($0.dropLast(4)) }
    XCTAssertEqual(Set(files), GuideCatalog.photoIDs)
  }

  func testSearchAcrossTabs() throws {
    let s = try GeneratedResources.strings()
    XCTAssertNil(GuideCatalog.search("a", text: { s.text($0, russian: false) }))
    XCTAssertNil(GuideCatalog.search("  ", text: { s.text($0, russian: false) }))
    let mildew = GuideCatalog.search("MILDEW", text: { s.text($0, russian: false) }) ?? []
    XCTAssertTrue(mildew.map(\.id).contains("powdery_mildew"))
    let ru = GuideCatalog.search("тля", text: { s.text($0, russian: true) }) ?? []
    XCTAssertTrue(ru.map(\.id).contains("aphids"))
    XCTAssertEqual(GuideCatalog.search("zzzqqq", text: { s.text($0, russian: false) }), [])
  }

  func testHighlight() {
    let pieces = GuideCatalog.highlight("Rust and rusty leaves", "rust")
    XCTAssertEqual(pieces.map(\.text), ["Rust", " and ", "rust", "y leaves"])
    XCTAssertEqual(pieces.map(\.match), [true, false, true, false])
    XCTAssertEqual(GuideCatalog.highlight("Rust", "r").map(\.match), [false])
  }

  func testRecentSearches() {
    var list = [String]()
    for query in ["rot", "mites", "rot", "a", "one", "two", "three", "four"] {
      list = GuideCatalog.recent(list, adding: query)
    }
    XCTAssertEqual(list, ["four", "three", "two", "one", "rot"])
  }

  func testSectionsFollowTheRenderer() throws {
    let s = try GeneratedResources.strings()
    let sections = GuideArticleText.sections(s.text("guide_powdery_mildew_content", russian: false))
    XCTAssertNil(sections.first?.header)
    XCTAssertTrue(sections.first?.body.hasPrefix("Powdery mildew is one") == true)
    XCTAssertEqual(sections.compactMap(\.header), ["SYMPTOMS", "CAUSES", "TREATMENT", "PREVENTION"])
    let ru = GuideArticleText.sections(s.text("guide_powdery_mildew_content", russian: true))
    XCTAssertEqual(ru.compactMap(\.header).count, 4)
    let treatment = try XCTUnwrap(sections.first { $0.header == "TREATMENT" })
    let lines = GuideArticleText.lines(treatment.body)
    XCTAssertEqual(lines.first?.marker, .number("1."))
    XCTAssertEqual(lines.first?.text, "Isolate the affected plant immediately")
    let symptoms = try XCTUnwrap(sections.first { $0.header == "SYMPTOMS" })
    XCTAssertEqual(GuideArticleText.lines(symptoms.body).first?.marker, .bullet)
    XCTAssertEqual(
      GuideArticleText.lines(symptoms.body).first?.text, "White/gray powder-like coating on leaves")
    // Every article parses into an intro or at least one section.
    for article in GuideCatalog.articles {
      XCTAssertFalse(GuideArticleText.sections(s.text(article.contentName, russian: false)).isEmpty)
    }
  }

  func testLinks() {
    XCTAssertEqual(
      GuideArticleText.runs("Use the [Water Calculator](tool:water) or [guide](guide:light_guide)."),
      [
        GuideArticleText.Run(text: "Use the "),
        GuideArticleText.Run(text: "Water Calculator", link: "tool:water"),
        GuideArticleText.Run(text: " or "),
        GuideArticleText.Run(text: "guide", link: "guide:light_guide"),
        GuideArticleText.Run(text: "."),
      ])
    XCTAssertEqual(GuideArticleText.runs("[x] no link"), [GuideArticleText.Run(text: "[x] no link")])
  }
}

final class SymptomFormTests: XCTestCase {
  func testTwoAnswersAndToggle() {
    var form = SymptomForm()
    XCTAssertFalse(form.canSubmit(online: true, busy: false))
    form.toggle("part", "leaves")
    form.toggle("symptom", "spots")
    XCTAssertTrue(form.canSubmit(online: true, busy: false))
    XCTAssertFalse(form.canSubmit(online: false, busy: false))
    XCTAssertFalse(form.canSubmit(online: true, busy: true))
    form.toggle("symptom", "spots")
    XCTAssertFalse(form.enough)
    form.toggle("symptom", "yellowing")
    form.toggle("symptom", "wilting")
    XCTAssertEqual(form.answers, ["part": "leaves", "symptom": "wilting"])
    XCTAssertTrue(form.isChosen("symptom", "wilting"))
    form.reset()
    XCTAssertTrue(form.answers.isEmpty)
  }
}

final class MyScansModelTests: XCTestCase {
  private func scan(_ key: String, days: Double = 0, warnings: [String]? = nil) -> Scan {
    var result = Diagnosis()
    result.class_name = key
    result.confidence = 0.876
    result.warnings = warnings
    return Scan(date: Date(timeIntervalSince1970: 1_700_000_000 - days * 86_400), result: result)
  }

  func testListingAndFilters() {
    let scans = [
      scan("healthy", days: 2), scan("leaf_spot", days: 1), scan("not_a_plant"),
      scan("pests", days: 3, warnings: ["blurry_image"]),
    ]
    let listed = MyScansModel.listed(scans)
    XCTAssertEqual(listed.map { $0.result.class_name }, ["leaf_spot", "healthy"])
    XCTAssertEqual(MyScansModel.filtered(listed, .healthy).map { $0.result.class_name }, ["healthy"])
    XCTAssertEqual(MyScansModel.filtered(listed, .diseased).map { $0.result.class_name }, ["leaf_spot"])
    XCTAssertEqual(MyScansModel.filtered(listed, .all).count, 2)
    XCTAssertEqual(MyScansModel.percent(listed[0]), 87)
    XCTAssertEqual(MyScansModel.status(listed[1]), .healthy)
  }

  func testAge() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    XCTAssertEqual(MyScansModel.age(now.addingTimeInterval(-3_600), now: now), .today)
    XCTAssertEqual(MyScansModel.age(now.addingTimeInterval(-86_400 * 1.5), now: now), .yesterday)
    XCTAssertEqual(MyScansModel.age(now.addingTimeInterval(-86_400 * 30.2), now: now), .daysAgo(30))
    let utc = TimeZone(identifier: "UTC")!
    XCTAssertEqual(
      MyScansModel.age(Date(timeIntervalSince1970: 0), now: now, timeZone: utc), .stamp("01.01.1970 00:00"))
  }
}

final class NotificationsLogTests: XCTestCase {
  private func item(_ type: String, _ at: Int, title: String? = "Pyrus", nick: String? = "Likikkpa")
    -> ForumActivityItem
  {
    ForumActivityItem(
      type: type, post_id: "p1", post_title: title, post_kind: nil, answer_id: "a\(at)", nickname: nick,
      created_at: at)
  }

  func testForumEventsFollowAndroidPlan() {
    let notice = ModNotice(
      action_id: "m1", action: "remove", target_type: "answer", reason_code: "spam", created_at: 250)
    let events = NotificationsPlan.forumEvents(
      activity: [item("answer_on_post", 300), item("answer_accepted", 200, title: " "), item("reply_to_answer", 50)],
      decisions: [notice], watermark: 100)
    XCTAssertEqual(events.map(\.createdAt), [200, 250, 300])
    XCTAssertEqual(events.map(\.type), ["forum_accepted", "forum_decision", "forum_answer"])
    XCTAssertEqual(events[0].title.name, "forum_notif_accepted_title")
    XCTAssertEqual(
      events[0].body, NotificationsPlan.Text(name: "forum_activity_accepted", arguments: [.resource("forum_kind_scan")]))
    XCTAssertEqual(events[0].deeplink, "forum_post:p1:a200")
    XCTAssertEqual(
      events[1].body,
      NotificationsPlan.Text(
        name: "mod_notice_heading", arguments: [.resource("mod_notice_answer_removed"), .resource("mod_reason_spam")]))
    XCTAssertEqual(events[1].deeplink, "forum_decision:m1")
    XCTAssertEqual(
      events[2].body,
      NotificationsPlan.Text(name: "forum_activity_answer", arguments: [.text("Likikkpa"), .text("Pyrus")]))
    XCTAssertTrue(NotificationsPlan.arrivesRead(createdAt: 0, watermark: 0, now: 8 * 86_400))
    XCTAssertFalse(NotificationsPlan.arrivesRead(createdAt: 0, watermark: 5, now: 8 * 86_400))
  }

  func testEveryTextNameExistsOnAndroid() throws {
    let s = try GeneratedResources.strings()
    var names = Set(NotificationsPlan.reasons.values)
    names.formUnion([
      "forum_notif_accepted_title", "forum_notif_reply_title", "forum_notif_answer_title", "forum_decision_title",
      "forum_activity_accepted", "forum_activity_reply", "forum_activity_answer", "forum_kind_scan",
      "mod_notice_heading", "mod_reason_reports", "reminder_notif_generic", "reminder_notif_watering",
      "reminder_notif_check", "reminder_notif_fertilize",
    ])
    for action in ["remove", "hide_auto", "warn", "mute", "ban", "lock", "move", "other"] {
      for case .resource(let name) in NotificationsPlan.decisionText(
        ModNotice(action_id: "x", action: action)
      ).arguments {
        names.insert(name)
      }
    }
    for name in names { XCTAssertTrue(s.hasString(name), name) }
  }

  func testReminderEvents() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let calendar = Calendar(identifier: .gregorian)
    var plant = Plant(name: "Ficus")
    plant.lastWatered = now.addingTimeInterval(-10 * 86_400)
    plant.interval = 7
    plant.wateringReminder = true
    var mist = CareReminder(type: "mist")
    mist.anchor = now.addingTimeInterval(-20 * 86_400)
    mist.note = "Leaves only"
    var silent = CareReminder(type: "rotate")
    silent.anchor = now.addingTimeInterval(-20 * 86_400)
    silent.notify = false
    plant.reminders = [mist, silent]
    var quiet = Plant(name: "Cactus")
    quiet.lastWatered = now.addingTimeInterval(-30 * 86_400)
    var garden = Garden()
    garden.plants = [plant, quiet]
    let events = NotificationsPlan.reminderEvents(garden, now: now, calendar: calendar, russian: false)
    XCTAssertEqual(events.count, 2)
    let watering = events.first { $0.title.name == "reminder_notif_watering" }
    XCTAssertEqual(watering?.title.arguments, [.text("Ficus")])
    XCTAssertEqual(watering?.body, .plain("Watering"))
    XCTAssertEqual(watering?.deeplink, "plant:" + plant.id.uuidString)
    let misting = events.first { $0.title.name == "reminder_notif_generic" }
    XCTAssertEqual(misting?.title.arguments, [.text("Misting"), .text("Ficus")])
    XCTAssertEqual(misting?.body, .plain("Leaves only"))
    // The same due occurrence keeps its key, so it is stored once.
    XCTAssertEqual(
      NotificationsPlan.reminderEvents(garden, now: now.addingTimeInterval(3_600), calendar: calendar, russian: false)
        .map(\.id), events.map(\.id))
  }

  func testLogReadStateDismissAndClear() {
    var log = NotificationsLog()
    let base = Date(timeIntervalSince1970: 1_000)
    func entry(_ id: String, _ offset: Double) -> NotificationEntry {
      NotificationEntry(
        id: id, type: "reminder", title: id, body: "", deeplink: nil, createdAt: base.addingTimeInterval(offset))
    }
    XCTAssertTrue(log.insert(entry("reminder.a", 0)))
    XCTAssertFalse(log.insert(entry("reminder.a", 5)))
    log.insert(entry("forum.b", 10))
    log.insert(entry("reminder.c", 20))
    XCTAssertEqual(log.unreadCount, 3)
    log.markRead("forum.b", at: base)
    XCTAssertEqual(log.sections.unread.map(\.id), ["reminder.c", "reminder.a"])
    XCTAssertEqual(log.sections.read.map(\.id), ["forum.b"])
    // A decision opened in place stays under "New" while the screen is open.
    XCTAssertEqual(log.sections(keepingNew: ["forum.b"]).unread.map(\.id), ["reminder.c", "forum.b", "reminder.a"])
    XCTAssertTrue(log.sections(keepingNew: ["forum.b"]).read.isEmpty)
    log.delete("reminder.a")
    XCTAssertFalse(log.insert(entry("reminder.a", 0)))
    log.markAllRead(at: base)
    XCTAssertEqual(log.unreadCount, 0)
    log.clear()
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertFalse(log.insert(entry("reminder.c", 0)))
    XCTAssertTrue(log.insert(entry("forum.b", 0)))
    XCTAssertEqual(log.dismissed, ["reminder.a", "reminder.c"])
    let data = try? JSONEncoder().encode(log)
    XCTAssertEqual(data.flatMap { try? JSONDecoder().decode(NotificationsLog.self, from: $0) }, log)
  }

  func testSanctionShowsOnTheNewestMuteOrBan() {
    let decisions = [
      ModNotice(action_id: "m1", action: "mute", created_at: 10),
      ModNotice(action_id: "m2", action: "ban", created_at: 30),
      ModNotice(action_id: "m3", action: "remove", created_at: 40),
    ]
    XCTAssertEqual(NotificationsPlan.sanctionHolder(decisions), "m2")
    XCTAssertNil(NotificationsPlan.sanctionHolder([decisions[2]]))
  }

  func testTargets() {
    let id = UUID()
    XCTAssertEqual(NotificationsPlan.target("forum_post:p1"), .post("p1", answer: nil))
    XCTAssertEqual(NotificationsPlan.target("forum_post:p1:a2"), .post("p1", answer: "a2"))
    XCTAssertEqual(NotificationsPlan.target("forum_decision:m1"), .decision("m1"))
    XCTAssertNil(NotificationsPlan.target("forum_decision:"))
    XCTAssertEqual(NotificationsPlan.decisionID("forum_decision:m1"), "m1")
    XCTAssertNil(NotificationsPlan.decisionID("forum_post:p1"))
    XCTAssertEqual(NotificationsPlan.target("plant:" + id.uuidString), .plant(id))
    XCTAssertNil(NotificationsPlan.target("plant:12"))
    XCTAssertNil(NotificationsPlan.target("future:1"))
    XCTAssertNil(NotificationsPlan.target(nil))
  }
}

final class LegalDocumentTests: XCTestCase {
  private func blocks(_ document: LegalDocument) throws -> [RulesBlock] {
    let url = GeneratedResources.root.appendingPathComponent(
      "android/app/src/main/assets/\(document.resource).html")
    return RulesParser.parse(try String(contentsOf: url, encoding: .utf8))
  }

  func testPrivacyPolicyParsesLikeAndroid() throws {
    let policy = try blocks(.privacy)
    XCTAssertEqual(policy.first?.kind, .title)
    XCTAssertTrue(policy.contains { $0.kind == .updated })
    XCTAssertGreaterThan(policy.filter { $0.kind == .heading }.count, 3)
    XCTAssertGreaterThan(policy.filter { $0.kind == .bullet }.count, 3)
    for block in policy {
      XCTAssertFalse(block.text(ru: true).isEmpty)
      XCTAssertFalse(block.text(ru: false).isEmpty)
      for run in block.ru + block.en {
        XCTAssertFalse(run.text.contains("<"), run.text)
      }
    }
    let links = policy.flatMap { $0.en + $0.ru }.compactMap(\.link)
    XCTAssertFalse(links.isEmpty)
    XCTAssertTrue(links.contains { $0.scheme == "mailto" })
  }

  func testRulesKeepTheirHeading() throws {
    let rules = try blocks(.rules)
    XCTAssertEqual(rules.first?.kind, .title)
    XCTAssertTrue(rules.contains { $0.kind == .heading && $0.text(ru: false) == "What belongs here" })
  }

  func testLinks() {
    XCTAssertTrue(LegalDocument.opens(URL(string: "mailto:a@b.c")))
    XCTAssertTrue(LegalDocument.opens(URL(string: "HTTPS://x.org")))
    XCTAssertFalse(LegalDocument.opens(URL(string: "javascript:alert(1)")))
    XCTAssertFalse(LegalDocument.opens(nil))
  }
}
