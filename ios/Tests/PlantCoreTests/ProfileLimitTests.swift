import Foundation
import XCTest

@testable import PlantCore

/// The limit dialog's model (Android `MeteredAccessUi`) and the Profile statistics.
final class LimitDialogTests: XCTestCase {
  private let analyze = URL(string: "https://pdis.arbuz.lol/api/analyze?family=gamma&locale=en")!

  private func headers(_ values: [String: String]) -> (String) -> String? {
    { values[$0] }
  }

  private let full = [
    "X-PlantDiseases-Plan": "free", "X-Quota-Limit": "15", "X-Quota-Remaining": "0",
    "X-Quota-Reset-At": "2026-12-16T00:00:00Z",
  ]

  func testOnlyACompleteQuotaAnswerIsADenial() {
    XCTAssertNil(MeteredDenial.read(status: 429, header: headers([:]), url: analyze, guest: false))
    var partial = full
    partial["X-Quota-Reset-At"] = " "
    XCTAssertNil(MeteredDenial.read(status: 429, header: headers(partial), url: analyze, guest: false))
    XCTAssertNil(MeteredDenial.read(status: 500, header: headers(full), url: analyze, guest: false))
    let denial = MeteredDenial.read(status: 429, header: headers(full), url: analyze, guest: true)
    XCTAssertEqual(denial?.plan, "free")
    XCTAssertEqual(denial?.limit, 15)
    XCTAssertEqual(denial?.feature, .analysis)
    XCTAssertEqual(denial?.guest, true)
    // A plan requirement needs no quota headers.
    XCTAssertEqual(
      MeteredDenial.read(status: 402, header: headers([:]), url: analyze, guest: false)?.status, 402)
  }

  func testFeatureComesFromTheRequest() {
    func feature(_ path: String) -> MeteredFeature {
      MeteredDenial.feature(of: URL(string: "https://pdis.arbuz.lol/api/" + path))
    }
    XCTAssertEqual(feature("analyze?family=frontier"), .frontier)
    XCTAssertEqual(feature("analyze?family=gamma"), .analysis)
    XCTAssertEqual(feature("identify?organ=auto"), .identify)
    XCTAssertEqual(feature("chat"), .chat)
    XCTAssertEqual(feature("care-plan"), .carePlan)
    XCTAssertEqual(feature("live/confirm"), .liveScan)
    XCTAssertEqual(feature("live/identify?locale=en&organ=auto"), .liveScan)
    XCTAssertEqual(feature("species-info"), .other)
  }

  func testRecordedDenialIsTakenOnce() {
    let denial = MeteredDenial.read(status: 429, header: headers(full), url: analyze, guest: false)
    MeteredDenial.record(denial)
    XCTAssertEqual(MeteredDenial.take(), denial)
    XCTAssertNil(MeteredDenial.take())
    MeteredDenial.record(denial)
    XCTAssertNil(MeteredDenial.take(now: Date().addingTimeInterval(120)))
  }

  func testDialogByPlan() throws {
    func dialog(plan: String, guest: Bool = false, status: Int = 429, url: URL? = nil)
      -> LimitDialog
    {
      var values = full
      values["X-PlantDiseases-Plan"] = plan
      let denial = MeteredDenial.read(
        status: status, header: headers(values), url: url ?? analyze, guest: guest)!
      return LimitDialog.make(denial)
    }
    let free = dialog(plan: "free")
    XCTAssertEqual(free.title, "metered_quota_title_analysis")
    XCTAssertEqual(free.icon, "ic_scan")
    XCTAssertEqual(free.message, "metered_quota_free_body")
    XCTAssertNil(free.hint)
    XCTAssertTrue(free.offerPlans)
    XCTAssertFalse(free.offerSignIn)
    XCTAssertNotNil(free.resetAt)

    let guest = dialog(plan: "free", guest: true)
    XCTAssertEqual(guest.hint, "metered_quota_guest_hint")
    XCTAssertTrue(guest.offerSignIn)

    XCTAssertEqual(dialog(plan: "plus").message, "metered_quota_plus_body")
    let pro = dialog(plan: " PRO ")
    XCTAssertEqual(pro.message, "metered_quota_pro_body")
    XCTAssertFalse(pro.offerPlans)

    let chat = dialog(plan: "free", url: URL(string: "https://pdis.arbuz.lol/api/chat"))
    XCTAssertEqual(chat.title, "metered_quota_title_chat")
    XCTAssertEqual(chat.icon, "ic_doctor_chat")

    let required = dialog(plan: "free", status: 402)
    XCTAssertEqual(required.title, "metered_pro_required_title")
    XCTAssertTrue(required.offerPlans)
    let active = dialog(plan: "pro", status: 402)
    XCTAssertEqual(active.title, "metered_pro_active_unavailable_title")
    XCTAssertFalse(active.offerPlans)
  }

  /// Plans hidden (Android `ProUi.ENABLED = false`): no plan wording and no plans button; a
  /// guest learns that signing in gives more.
  func testDialogWhilePlansAreHidden() throws {
    func dialog(guest: Bool, status: Int = 429) -> LimitDialog {
      let denial = MeteredDenial.read(
        status: status, header: headers(full), url: analyze, guest: guest)!
      return LimitDialog.make(denial, plansOffered: false)
    }
    let member = dialog(guest: false)
    XCTAssertEqual(member.message, "metered_quota_body_analysis")
    XCTAssertNil(member.hint)
    XCTAssertFalse(member.offerPlans)
    XCTAssertFalse(member.offerSignIn)
    XCTAssertNotNil(member.resetAt)
    let guest = dialog(guest: true)
    XCTAssertEqual(guest.hint, "metered_quota_guest_hint")
    XCTAssertFalse(guest.offerPlans)
    XCTAssertTrue(guest.offerSignIn)
    let required = dialog(guest: true, status: 402)
    XCTAssertEqual(required.message, "metered_unavailable_body")
    XCTAssertFalse(required.offerPlans)
    XCTAssertTrue(required.offerSignIn)
  }

  func testScanCardWhilePlansAreHidden() throws {
    func card(_ error: Error, member: Bool, plan: String = "free") throws -> MeteredRefusal {
      try XCTUnwrap(
        MeteredRefusal.make(
          error, feature: .analysis, member: member, plan: plan, plansOffered: false))
    }
    for plan in ["free", "plus", "pro"] {
      let member = try card(APIError.quota, member: true, plan: plan)
      XCTAssertEqual(member.offer, .none)
      for text in [member.body.en, member.body.ru] {
        XCTAssertFalse(text.contains("Plus") || text.contains("Pro") || text.contains("PRO"), text)
      }
    }
    let guest = try card(APIError.quota, member: false)
    XCTAssertEqual(guest.offer, .signIn)
    XCTAssertTrue(guest.body.en.hasSuffix("Signed-in accounts get a bigger daily allowance."))
    let required = try card(APIError.server(402), member: false)
    XCTAssertEqual(required.offer, .signIn)
    XCTAssertFalse(required.title.en.contains("PRO"))
    // With plans on screen, a free member is still sent to them.
    XCTAssertEqual(
      MeteredRefusal.make(APIError.quota, feature: .analysis, member: true, plan: "free")?.offer,
      .plans)
  }

  func testResetDuration() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    XCTAssertEqual(LimitReset.until(now.addingTimeInterval(30), now: now), .soon)
    XCTAssertEqual(LimitReset.until(now.addingTimeInterval(-300), now: now), .soon)
    XCTAssertEqual(LimitReset.until(now.addingTimeInterval(59 * 60 + 59), now: now), .minutes(59))
    XCTAssertEqual(LimitReset.until(now.addingTimeInterval(3 * 3600), now: now), .hours(3))
    XCTAssertEqual(
      LimitReset.until(now.addingTimeInterval(5 * 3600 + 12 * 60), now: now), .hoursMinutes(5, 12))
  }

  func testEveryDialogTextIsAnAndroidString() throws {
    let strings = try GeneratedResources.strings()
    for name in LimitDialog.resourceNames {
      XCTAssertNotNil(strings.en.strings[name], name)
      XCTAssertNotNil(strings.ru.strings[name], name)
    }
    let images = try GeneratedResources.names("imageset")
    let features: [MeteredFeature] = [
      .analysis, .frontier, .identify, .chat, .carePlan, .liveScan, .other,
    ]
    for feature in features {
      let icon = LimitDialog.FeatureCopy.of(feature).icon
      XCTAssertTrue(images.contains(icon), icon)
    }
    XCTAssertTrue(images.contains("ic_lock"))
  }
}

final class ProfileStatsTests: XCTestCase {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  private func scan(_ result: Diagnosis, daysAgo: Int, now: Date) -> Scan {
    Scan(date: now.addingTimeInterval(TimeInterval(-daysAgo * 86_400)), result: result)
  }

  func testCountsOnlyPlantScans() {
    // Tuesday 15 December 2026, noon UTC.
    let now = Date(timeIntervalSince1970: 1_797_336_000)
    let spot = Diagnosis(class_name: "leaf_spot", disease_name: "Leaf spot", disease_name_ru: "Пятнистость", is_healthy: false)
    let rust = Diagnosis(class_name: "rust", disease_name: "Rust", is_healthy: false)
    let scans = [
      scan(Diagnosis(class_name: "healthy", is_healthy: true), daysAgo: 0, now: now),
      scan(spot, daysAgo: 0, now: now),
      scan(spot, daysAgo: 1, now: now),
      scan(rust, daysAgo: 6, now: now),
      scan(rust, daysAgo: 7, now: now),
      scan(spot, daysAgo: 8, now: now),
      scan(Diagnosis(class_name: "not_a_plant"), daysAgo: 0, now: now),
      scan(Diagnosis(class_name: "leaf_spot", abstained: true), daysAgo: 0, now: now),
    ]
    let stats = ProfileStats(scans: scans, russian: false, now: now, calendar: calendar)
    XCTAssertEqual(stats.total, 6)
    XCTAssertEqual(stats.healthy, 1)
    XCTAssertEqual(stats.diseased, 5)
    XCTAssertEqual(stats.healthRate, 16)
    XCTAssertEqual(stats.mostCommon, "Leaf spot")
    XCTAssertEqual(stats.topIssues, [.init(name: "Leaf spot", count: 3), .init(name: "Rust", count: 2)])
    XCTAssertEqual(stats.week.map(\.count), [1, 0, 0, 0, 0, 1, 2])
    XCTAssertEqual(stats.week.last?.weekday, 3)
    XCTAssertEqual(stats.week.first?.weekday, 4)
    let russian = ProfileStats(scans: scans, russian: true, now: now, calendar: calendar)
    XCTAssertEqual(russian.mostCommon, "Пятнистость")
    XCTAssertEqual(russian.topIssues.last?.name, "Rust")
  }

  func testNoScans() {
    let stats = ProfileStats(scans: [], russian: false)
    XCTAssertEqual(stats.total, 0)
    XCTAssertEqual(stats.healthRate, 0)
    XCTAssertNil(stats.mostCommon)
    XCTAssertEqual(stats.week.count, 7)
  }
}
