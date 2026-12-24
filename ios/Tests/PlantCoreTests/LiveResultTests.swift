import XCTest

@testable import PlantCore

/// The rules of Android's `LiveResultModelTest`: a leaf, the plant, the place of the damage and
/// two scans side by side.
final class LiveResultTests: XCTestCase {
  private let healthy = liveAnswer("healthy")
  private let spots = liveAnswer("leaf_spot")
  private let weakBox = Box(left: 0, top: 0, right: 0.1, bottom: 0.1)

  private func combine(_ responses: Diagnosis?...) -> LiveVerdict {
    LiveVerdict(responses.enumerated().map { liveRow($0.offset, $0.element, confirmed: true) })
  }

  private func assertSame(
    _ a: Diagnosis?, _ b: Diagnosis?, _ message: String = "", line: UInt = #line
  ) {
    XCTAssertEqual(json(a), json(b), message, line: line)
  }

  func testAllHealthyUsesTheStrongestAcceptedHealthyAnswer() {
    let best = liveAnswer("healthy", 0.95)
    let result = combine(healthy, best)
    assertSame(result.main, best)
    XCTAssertEqual(result.healthy, 2)
    XCTAssertEqual(result.unresolved, 0)
    XCTAssertTrue(result.diseases.isEmpty)
    XCTAssertFalse(result.uncertain)
  }

  func testMixedLeavesUseTheMostFrequentDiseaseAndItsBestPhoto() {
    let best = liveAnswer("leaf_spot", 0.90)
    let result = combine(spots, healthy, liveAnswer("pests", 0.99), best, nil)
    assertSame(result.main, best)
    XCTAssertEqual(result.checked, 5)
    XCTAssertEqual(result.accepted, 4)
    XCTAssertEqual(result.healthy, 1)
    XCTAssertEqual(result.unresolved, 1)
    XCTAssertEqual(result.diseases.map(\.key), ["leaf_spot", "pests"])
    XCTAssertEqual(result.diseases.map(\.count), [2, 1])
    XCTAssertEqual(result.diseases.first?.bestLeafID, 3)
  }

  func testTiedCountsUseTheMeanNotTheHighestConfidence() {
    let pests = liveAnswer("pests", 0.90)
    let result = combine(liveAnswer("leaf_spot", 0.99), pests, liveAnswer("leaf_spot", 0.75), pests)
    assertSame(result.main, pests)
    // An exact tie keeps the order of the leaves.
    assertSame(combine(spots, liveAnswer("pests")).main, spots)
    assertSame(combine(liveAnswer("pests"), spots).main, liveAnswer("pests"))
  }

  func testAMissingMajorityPreventsHealthyButCannotHideADisease() {
    XCTAssertNil(combine(healthy, nil, nil).main)
    assertSame(combine(healthy, nil).main, healthy)
    assertSame(combine(spots, nil, nil).main, spots)
    XCTAssertNil(combine(nil, nil).main)
    XCTAssertEqual(combine(nil, nil).unresolved, 2)
  }

  func testWeakAnswersAreUncertainAndRejectedOnesAreNoFindings() {
    let result = combine(
      healthy.with { $0.warnings = ["uncertain_healthy"] },
      spots.with { $0.abstained = true },
      spots.with { $0.verdict_status = "abstained" },
      spots.with { $0.verdict_status = "rejected" },
      spots.with { $0.prediction_set = .init(classes: ["leaf_spot", "healthy"]) },
      healthy.with { $0.warnings = ["blurry_image"] },
      liveAnswer("not_a_plant"),
      liveAnswer("pests", 0.70),
      spots.with { $0.class_name = "pests" })
    XCTAssertEqual(result.unresolved, 6)
    XCTAssertEqual(result.accepted, 3)
    XCTAssertEqual(result.healthy, 1)
    XCTAssertEqual(result.diseases.map(\.key), ["leaf_spot", "pests"])
    XCTAssertFalse(result.diseases.contains(where: \.certain))
    XCTAssertEqual(result.main?.class_name, "leaf_spot")
    XCTAssertTrue(result.uncertain)
  }

  func testCertainAnswersOutrankMoreFrequentUncertainOnes() {
    let weakPests = liveAnswer("pests", 0.70)
    let certain = combine(weakPests, weakPests, spots)
    assertSame(certain.main, spots)
    XCTAssertFalse(certain.uncertain)
    XCTAssertEqual(certain.diseases.map(\.key), ["leaf_spot", "pests"])
    let healthyLed = combine(healthy, healthy, weakPests)
    assertSame(healthyLed.main, healthy)
    XCTAssertEqual(healthyLed.diseases.map(\.certain), [false])
    let weakHealthy = healthy.with { $0.warnings = ["uncertain_healthy"] }
    let weak = combine(weakHealthy, weakHealthy, weakPests)
    assertSame(weak.main, weakHealthy)
    XCTAssertTrue(weak.uncertain)
    assertSame(combine(weakHealthy, weakPests).main, weakPests)
  }

  func testAHealthyVerdictKeepsUncertainDiseasesOffTheCard() {
    let leaves = [liveLeaf(1, healthy), liveLeaf(2, healthy), liveLeaf(3, liveAnswer("pests", 0.70))]
    let card = LiveScan(passID: UUID(), leaves: leaves, species: nil, date: Date()).card
    XCTAssertEqual(card.classKey, "healthy")
    XCTAssertEqual(card.diseaseCount, 0)
    XCTAssertEqual(card.affected, 0)
  }

  func testRowsKeepTheModelButHideAnUnacceptedClass() {
    let second = liveAnswer("pests", 0.93, family: "frontier")
    let row = liveRow(8, second)
    XCTAssertEqual(row.state, .diseased)
    assertSame(row.answer, second)
    XCTAssertEqual(row.family, "frontier")
    XCTAssertEqual(row.confidence, 0.93)
    assertSame(combine(healthy, second).main, second)
    let rejected = liveRow(8, second.with { $0.warnings = ["nap_ood_gated"] }, confirmed: true)
    XCTAssertNil(rejected.answer)
    XCTAssertNil(rejected.confidence)
    XCTAssertEqual(rejected.family, "frontier")
    XCTAssertEqual(rejected.abstention, "ood")
    XCTAssertEqual(rejected.reason, .abstained)
    XCTAssertEqual(rejected.state, .unsure)
    let weak = spots.with { $0.warnings = ["low_confidence"] }
    let shown = liveRow(4, weak)
    XCTAssertEqual(shown.reason, .warning)
    assertSame(shown.answer, weak)
    XCTAssertFalse(shown.certain)
    XCTAssertEqual(liveRow(4, nil).reason, .missing)
    XCTAssertEqual(liveRow(4, spots.with { $0.available = false }).reason, .missing)
  }

  func testEveryDoubtHasItsReason() {
    XCTAssertEqual(liveRow(1, liveAnswer("pests", 0.74)).reason, .lowConfidence)
    XCTAssertEqual(
      liveRow(1, spots.with { $0.prediction_set = .init(classes: ["leaf_spot", "pests"]) }).reason,
      .ambiguous)
    XCTAssertEqual(liveRow(1, spots.with { $0.verdict_status = "rejected" }).reason, .rejected)
    // A clear answer that the review did not accept: the pass has moved on to another photo.
    let refused = liveRow(1, spots, confirmed: false)
    XCTAssertNil(refused.answer)
    XCTAssertEqual(refused.reason, .unconfirmed)
    XCTAssertNil(liveRow(1, spots).reason)
  }

  func testASuspectedClassMakesAHealthyVerdictUncertain() {
    let warning = ["disease_suspected:pests"]
    let warned = healthy.with { $0.warnings = warning }
    let row = liveRow(1, warned, confirmed: true)
    XCTAssertTrue(row.showsSuspected)
    assertSame(row.answer, warned)
    XCTAssertFalse(row.certain)
    XCTAssertFalse(liveRow(1, warned.with { $0.verdict_status = "rejected" }).showsSuspected)
    XCTAssertFalse(liveRow(1, warned.with { $0.abstained = true }).showsSuspected)
    XCTAssertFalse(liveRow(1, spots.with { $0.warnings = warning }).showsSuspected)
    let result = combine(warned, spots.with { $0.family_fallback_reason = "unavailable" })
    assertSame(result.main, warned)
    XCTAssertTrue(result.uncertain)
    XCTAssertEqual(result.unresolved, 1)
  }

  func testAnUnattributablePhotoGivesNoDiagnosis() {
    let crowded = spots.region { $0.regions = ($0.regions ?? []) + ($0.regions ?? []) }
    let wide = Box(left: 0.1, top: 0.1, right: 0.8, bottom: 0.8)
    XCTAssertNil(liveRow(1, crowded, confirmed: true, box: wide).answer)
    XCTAssertNil(liveRow(1, healthy, confirmed: false).answer)
    XCTAssertNil(liveRow(2, spots, confirmed: true, box: weakBox).answer)
  }

  func testOnlyACertainAnswerColoursTheLeaf() {
    let weak = liveRow(1, liveAnswer("pests", 0.6))
    XCTAssertEqual(weak.state, .diseased)
    XCTAssertEqual(weak.outline, .unsure)
    let doubtful = liveRow(1, healthy.with { $0.warnings = ["uncertain_healthy"] })
    XCTAssertEqual(doubtful.state, .healthy)
    XCTAssertEqual(doubtful.outline, .unsure)
    XCTAssertEqual(liveRow(1, spots).outline, .diseased)
    XCTAssertEqual(liveRow(1, healthy).outline, .healthy)
  }

  func testAnAnswerAboutANeighbourNamesNoSuspectOnThisLeaf() {
    let warned = healthy.with { $0.warnings = ["uncertain_healthy", "disease_suspected:pests"] }
    let row = liveRow(1, warned, box: weakBox)
    XCTAssertNil(row.answer)
    XCTAssertFalse(row.showsSuspected)
    XCTAssertEqual(row.reason, .unconfirmed)
  }

  func testASecondPhotoBacksAClearAnswerButNeverMakesTwoWeakOnesClear() {
    func row(_ first: Diagnosis?, _ second: Diagnosis?) -> LiveLeafRow {
      liveRow(1, first, second: liveView(second))
    }
    let weak = liveAnswer("leaf_spot", 0.6)
    let both = row(spots, liveAnswer("leaf_spot", 0.9))
    XCTAssertTrue(both.certain)
    XCTAssertEqual(both.view, 1)
    for other in [nil, spots.with { $0.abstained = true }, weak] {
      let first = row(spots, other)
      XCTAssertTrue(first.certain)
      assertSame(first.answer, spots)
      XCTAssertEqual(first.view, 0)
      let second = row(other, spots)
      XCTAssertTrue(second.certain)
      assertSame(second.answer, spots)
      XCTAssertEqual(second.view, 1)
      XCTAssertNil(second.reason)
    }
    let twoWeak = row(weak, liveAnswer("leaf_spot", 0.7))
    XCTAssertFalse(twoWeak.certain)
    XCTAssertEqual(twoWeak.confidence, 0.7)
    XCTAssertEqual(twoWeak.reason, .lowConfidence)
    XCTAssertEqual(twoWeak.outline, .unsure)
    // A certain answer leads also when the other photo of the class is more confident.
    let sureOfItself = liveAnswer("leaf_spot", 0.99).with { $0.warnings = ["low_confidence"] }
    XCTAssertEqual(row(spots, sureOfItself).view, 0)
  }

  func testTwoPhotosThatNameDifferentClassesLeaveTheLeafUncertain() {
    let clearPests = liveAnswer("pests", 0.95)
    let weakPests = liveAnswer("pests", 0.6)
    for (other, strongest) in [(clearPests, clearPests), (weakPests, spots)] {
      for (first, second) in [(spots, other), (other, spots)] {
        let row = liveRow(1, first, second: liveView(second))
        XCTAssertFalse(row.certain)
        XCTAssertEqual(row.reason, .disagree)
        assertSame(row.answer, strongest)
        XCTAssertEqual(Set(row.possible), ["leaf_spot", "pests"])
        XCTAssertEqual(row.outline, .unsure)
        XCTAssertTrue(LiveVerdict([row]).uncertain)
      }
    }
    // Weak and more confident, but about another class: the clear answer alone is not enough.
    let sure = liveAnswer("pests", 0.97).with { $0.warnings = ["uncertain"] }
    let row = liveRow(1, spots, second: liveView(sure))
    XCTAssertFalse(row.certain)
    assertSame(row.answer, sure)
  }

  func testADiseaseOnOnePhotoIsNotHiddenByTheHealthyOther() {
    let sure = liveAnswer("healthy", 0.95)
    let pests = liveAnswer("pests", 0.93)
    let single = liveLeaf(1, healthy)
    for (first, second) in [(sure, pests), (pests, sure)] {
      let row = liveRow(2, first, second: liveView(second))
      assertSame(row.answer, sure)
      assertSame(row.vote, pests)
      XCTAssertEqual(row.state, .diseased)
      XCTAssertEqual(row.outline, .unsure)

      let leaves = [single, liveLeaf(2, first, second: liveView(second))]
      let even = LiveVerdict(leaves.map { LiveLeafRow($0) })
      XCTAssertEqual(even.main?.class_name, "healthy")
      XCTAssertTrue(even.uncertain)
      XCTAssertEqual(even.healthy, 1)
      XCTAssertEqual(even.unresolved, 0)
      XCTAssertEqual(even.diseases.map(\.key), ["pests"])
      XCTAssertEqual(even.diseases.first?.certain, false)
      XCTAssertEqual(even.diseases.first?.meanConfidence ?? 0, 0.93, accuracy: 1e-3)
      XCTAssertTrue(
        LiveScan(passID: UUID(), leaves: leaves, species: nil, date: Date()).card.uncertain)

      let most = LiveVerdict(
        [LiveLeafRow(single)] + (2...4).map { liveRow($0, first, second: liveView(second)) })
      assertSame(most.main, pests)
      XCTAssertEqual(most.diseases.map(\.count), [3])
      XCTAssertTrue(most.uncertain)
    }
    // Both photos show a sick leaf. They only disagree about the disease.
    let sick = LiveVerdict(
      (0..<3).map { liveRow($0, healthy) } + [liveRow(9, spots, second: liveView(pests))])
    XCTAssertEqual(sick.main?.class_name, "healthy")
    XCTAssertTrue(sick.uncertain)
  }

  func testALeafWaitsUntilOnePhotoHasAUsableAnswer() {
    let waiting = liveRow(1, nil, pending: true)
    XCTAssertTrue(waiting.waiting)
    XCTAssertNil(waiting.reason)
    let second = liveView(nil)
    let blurry = spots.with { $0.abstained = true }
    XCTAssertTrue(liveRow(1, blurry, second: second, pending: true).waiting)
    XCTAssertFalse(liveRow(1, spots, second: second, pending: true).waiting)
    let finished = liveRow(1, blurry, second: second)
    XCTAssertFalse(finished.waiting)
    XCTAssertEqual(finished.reason, .abstained)
  }

  func testTheDamageHasAPlaceOnlyWhenOtherPartsWereCheckedToo() {
    func band(_ leaves: (Diagnosis, Int?)...) -> Int? {
      LiveBand.affected(leaves.enumerated().map { liveRow($0.offset, $0.element.0, band: $0.element.1) })
    }
    let low = (spots, Optional(2))
    XCTAssertEqual(band(low, low, low, (healthy, 0)), 2)
    XCTAssertEqual(band(low, low, low, (liveAnswer("pests"), 1)), 2)
    XCTAssertNil(band(low, low, low))
    XCTAssertNil(band(low, low, low, (healthy, nil)))
    XCTAssertNil(band(low, low, low, (liveAnswer("pests", 0.6), 0)))
    XCTAssertNil(band(low, low, (healthy, 0)))
    XCTAssertNil(band(low, low, low, (spots, 0), (spots, 1)))
    XCTAssertNil(band(low, low, low, (spots, nil), (spots, nil), (healthy, 0)))
  }

  func testAComparisonCountsCertainAnswersAndNamesTheUnclearLeaves() throws {
    let weak = liveAnswer("pests", 0.7)
    func leaves(_ answers: Diagnosis?...) -> [LiveScanLeaf] {
      answers.enumerated().map { liveLeaf($0.offset, $0.element) }
    }
    let date = Date(timeIntervalSince1970: 5)
    let saved = LiveScan(
      passID: UUID(), leaves: leaves(spots, spots, weak, healthy), species: nil, date: date)
    let now = leaves(spots, healthy, healthy, weak, nil).map { LiveLeafRow($0) }
    let comparison = try XCTUnwrap(LiveComparison(now, previous: saved))
    XCTAssertEqual(comparison.now.affected, 1)
    XCTAssertEqual(comparison.now.clear, 3)
    XCTAssertEqual(comparison.now.unclear, 2)
    XCTAssertEqual(comparison.before.affected, 2)
    XCTAssertEqual(comparison.before.clear, 3)
    XCTAssertEqual(comparison.before.unclear, 1)
    XCTAssertEqual(comparison.beforeDate, date)
    XCTAssertNil(LiveComparison([], previous: saved))
  }

  func testLeavesNobodyCouldJudgeNeverLookLikeAnImprovement() {
    func scan(_ leaves: [LiveScanLeaf]) -> LiveScan {
      LiveScan(passID: UUID(), leaves: leaves, species: nil, date: Date())
    }
    let before = scan(
      (0..<5).map { liveLeaf($0, liveAnswer("pests")) } + (5..<8).map { liveLeaf($0, healthy) })
    let clear = liveRow(0, healthy)
    for answer in [liveAnswer("pests", 0.7), spots.with { $0.abstained = true }, nil] {
      XCTAssertNil(LiveComparison([clear] + (1..<8).map { liveRow($0, answer) }, previous: before))
      let earlier = scan((1..<8).map { liveLeaf($0, answer) } + [liveLeaf(0, spots)])
      XCTAssertNil(LiveComparison([clear], previous: earlier))
    }
  }

  func testAnEmptySampleHasNoVerdict() {
    let result = combine()
    XCTAssertNil(result.main)
    XCTAssertFalse(result.uncertain)
    XCTAssertEqual([result.checked, result.accepted, result.unresolved], [0, 0, 0])
  }
}

/// The rules of Android's `LiveConfirmationPolicyTest`: whether an answer about a photo is about
/// the leaf in it.
final class LiveConfirmationTests: XCTestCase {
  /// Fills less than 0.6 of the picture, so other leaves may share it.
  private let wide = Box(left: 0.1, top: 0.1, right: 0.8, bottom: 0.8)
  private typealias Region = Diagnosis.Detection.Region
  private let region = Region(x: 80, y: 60, width: 640, height: 480)

  private func result(_ key: String = "pests") -> Diagnosis {
    liveAnswer(key, 1).with { $0.prediction_set = .init(classes: [key]) }
  }

  func testAnUnsafeDiagnosisNeverConfirms() {
    let ok = result()
    XCTAssertTrue(ok.canConfirmLeaf(resultBox))
    XCTAssertTrue(result("healthy").canConfirmLeaf(resultBox))
    let unsafe: [(String, (inout Diagnosis) -> Void)] = [
      ("unavailable", { $0.available = false }),
      ("abstained", { $0.abstained = true }),
      ("reason", { $0.abstention_reason = "ood" }),
      ("no status", { $0.verdict_status = nil }),
      ("status", { $0.verdict_status = "abstained" }),
      ("blurry", { $0.warnings = ["blurry_image"] }),
      ("low", { $0.warnings = ["low_confidence"] }),
      ("set", { $0.prediction_set = .init(classes: ["pests", "leaf_spot"]) }),
      ("other set", { $0.prediction_set = .init(classes: ["healthy"]) }),
      ("unknown", { $0.class_name = "unknown" }),
      ("no probabilities", { $0.all_probs = [:] }),
      ("healthy flag", { $0.is_healthy = true }),
      ("score", { $0.confidence = 0.1 }),
      ("aqua", { $0.family = "aqua" }),
      ("no family", { $0.family = nil }),
      ("family", { $0.family = "frontier" }),
      ("requested", { $0.requested_family = "frontier" }),
      ("fallback", { $0.family_fallback_reason = "unavailable" }),
      ("detection", { $0.detection?.is_diseased = false }),
    ]
    for (name, change) in unsafe {
      XCTAssertFalse(ok.with(change).canConfirmLeaf(resultBox), name)
    }
    XCTAssertFalse(result("not_a_plant").canConfirmLeaf(resultBox))
  }

  func testFrontierConfirmsUnderTheSameRulesAsGamma() {
    let second = result().with {
      $0.family = "frontier"
      $0.requested_family = "frontier"
    }
    XCTAssertTrue(second.canConfirmLeaf(resultBox))
    XCTAssertFalse(second.with { $0.warnings = ["low_confidence"] }.canConfirmLeaf(resultBox))
    XCTAssertFalse(
      liveAnswer("pests", 0.7, family: "frontier").canConfirmLeaf(resultBox))
    XCTAssertFalse(second.with { $0.abstained = true }.canConfirmLeaf(resultBox))
  }

  func testALeafPhotoIsAboutItsTargetDespiteNeighbourEdges() {
    let ok = result()
    let edge = Region(x: 0, y: 0, width: 90, height: 600)
    XCTAssertTrue(ok.region { $0.regions = [self.region, edge] }.canConfirmLeaf(resultBox))
    let none = ok.region {
      $0.primary_region = nil
      $0.regions = []
    }
    XCTAssertTrue(none.canConfirmLeaf(resultBox))
    XCTAssertFalse(none.canConfirmLeaf(wide))
    let neighbour = ok.region {
      $0.primary_region = edge
      $0.regions = [self.region, edge]
    }
    XCTAssertFalse(neighbour.canConfirmLeaf(resultBox))
  }

  func testAWeakAnswerDescribesTheLeafWithoutConfirmingIt() {
    let ok = result()
    for answer in [
      ok.with { $0.warnings = ["low_confidence"] },
      ok.with { $0.prediction_set = .init(classes: ["pests", "leaf_spot"]) },
      ok.region { $0.is_diseased = false },
    ] {
      XCTAssertTrue(answer.describesLeaf(resultBox))
      XCTAssertFalse(answer.canConfirmLeaf(resultBox))
    }
    XCTAssertFalse(ok.with { $0.abstained = true }.describesLeaf(resultBox))
    XCTAssertFalse(ok.with { $0.warnings = ["blurry_image"] }.describesLeaf(resultBox))
    XCTAssertFalse(ok.describesLeaf(Box(left: 0, top: 0, right: 0.4, bottom: 0.4)))
  }

  func testAWideFrameWithSeveralOrInconsistentRegionsCannotConfirm() {
    let ok = result()
    let other = Region(x: 0, y: 0, width: 64, height: 48)
    for regions in [[], [other], [region, other]] {
      XCTAssertFalse(ok.region { $0.regions = regions }.canConfirmLeaf(wide))
    }
    XCTAssertTrue(ok.canConfirmLeaf(wide))
  }

  func testAMismatchedLeafOrABrokenDetectionNeverConfirms() {
    let ok = result()
    XCTAssertFalse(ok.canConfirmLeaf(Box(left: 0, top: 0, right: 0.4, bottom: 0.4)))
    XCTAssertFalse(ok.canConfirmLeaf(Box(left: -0.1, top: 0, right: 1, bottom: 1)))
    let broken: [(inout Diagnosis.Detection) -> Void] = [
      { $0.primary_region = nil },
      { $0.image_width = 0 },
      { $0.image_height = nil },
      { $0.image_width = 1025 },
      {
        $0.primary_region = Region(x: -1, y: 60, width: 640, height: 480)
        $0.regions = [$0.primary_region!]
      },
      {
        $0.primary_region = Region(x: 80, y: 60, width: .max, height: 480)
        $0.regions = [$0.primary_region!]
      },
      { $0.primary_region = Region(x: 80, y: 60, width: 40, height: 480) },
    ]
    for (index, change) in broken.enumerated() {
      XCTAssertFalse(ok.region(change).canConfirmLeaf(resultBox), "\(index)")
    }
    XCTAssertFalse(ok.with { $0.detection = nil }.canConfirmLeaf(resultBox))
  }
}
