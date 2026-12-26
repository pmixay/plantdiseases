import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class CommunityLogicTests: XCTestCase {
  func post(_ id: String, author: String = "ca1", state: String = "visible", mine: Bool = false)
    -> ForumPost
  {
    var post = ForumPost(id: id)
    post.author = ForumAuthor(nickname: "n", author_token: author, is_me: mine)
    post.state = state
    post.title = id
    return post
  }

  func answer(_ id: String, parent: String? = nil, author: String? = "ca1", state: String = "visible")
    -> ForumAnswer
  {
    var answer = ForumAnswer(id: id)
    answer.parent_id = parent
    answer.author = author.map { ForumAuthor(nickname: "n", author_token: $0) }
    answer.state = state
    return answer
  }

  func json(_ request: URLRequest) throws -> [String: Any] {
    try XCTUnwrap(
      JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
  }

  func query(_ request: URLRequest) -> [String: String] {
    let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
  }

  // MARK: lists

  func testCursorMergeKeepsOrderWithoutDuplicates() {
    var first = post("fp1")
    first.like_count = 1
    let page1 = [first, post("fp2")]
    var fresh = post("fp1")
    fresh.like_count = 5
    let merged = ForumList.merge(page1, [post("fp2"), fresh, post("fp3")], blocked: [])
    XCTAssertEqual(merged.map(\.id), ["fp1", "fp2", "fp3"])
    XCTAssertEqual(merged[0].like_count, 5)
    XCTAssertEqual(ForumList.merge([], page1, blocked: []).map(\.id), ["fp1", "fp2"])
  }

  func testInvisibleAndBlockedPostsStayOff() {
    let page = [
      post("fp1"), post("fp2", state: "removed"), post("fp3", author: "caX"),
      post("fp4", state: "hidden", mine: true), post("fp5", state: "hidden"),
      post("fp6", state: "deleted", mine: true),
    ]
    XCTAssertEqual(ForumList.merge([], page, blocked: ["caX"]).map(\.id), ["fp1", "fp4"])
    // A block takes effect on the posts already on screen.
    XCTAssertEqual(ForumList.merge([post("fp3", author: "caX")], [], blocked: ["caX"]), [])
  }

  func testBlockedAnswersTakeTheirRepliesAlong() {
    let answers = [
      answer("fa1", author: nil), answer("fa2", parent: "fa1", author: "caX"),
      answer("fa3", parent: "fa2", author: "ca2"), answer("fa4", author: "ca2"),
      answer("fa5", author: nil, state: "removed"), answer("fa6", parent: "fa5"),
      answer("fa7", author: nil, state: "removed"),
    ]
    XCTAssertEqual(
      ForumList.answers(answers, blocked: ["caX"]).map(\.id), ["fa1", "fa4", "fa5", "fa6"])
    XCTAssertEqual(
      ForumList.answers(answers, blocked: ["ca1"]).map(\.id), ["fa1", "fa2", "fa3", "fa4"])
  }

  func testOptimisticLikeAndRollback() {
    var card = post("fp1")
    card.like_count = 0
    let before = card.likeState
    card.likeState = before.toggled()
    XCTAssertEqual(card.liked_by_me, true)
    XCTAssertEqual(card.like_count, 1)
    card.likeState = card.likeState.toggled()
    XCTAssertEqual(card.likeState, LikeState(liked: false, count: 0))
    // Rollback restores exactly the state before the tap.
    var list = [card]
    list = ForumList.updating(list, "fp1") { $0.likeState = before.toggled() }
    list = ForumList.updating(list, "fp1") { $0.likeState = before }
    XCTAssertEqual(list[0].likeState, before)
    XCTAssertFalse(post("fp9", mine: true).likable)
  }

  func testReactions() {
    let none = ReactionState(mine: nil, likes: 2, notHelpful: 1)
    let liked = none.tapping("like")
    XCTAssertEqual(liked, ReactionState(mine: "like", likes: 3, notHelpful: 1))
    XCTAssertEqual(liked.tapping("like"), none)
    XCTAssertEqual(liked.tapping("not_helpful"), ReactionState(mine: "not_helpful", likes: 2, notHelpful: 2))
  }

  // MARK: drafts

  func testPostDraftValidation() {
    var draft = ForumDraft()
    XCTAssertEqual(draft.problems()[.title], ForumRefusal.titleRequired)
    XCTAssertEqual(draft.problems()[.body], ForumRefusal.bodyRequired)
    draft.title = String(repeating: "a", count: ForumLimits.title + 1)
    draft.mediaIDs = ["fm1"]
    XCTAssertEqual(draft.problems()[.title], ForumRefusal.tooLong(140))
    XCTAssertNil(draft.problems()[.body])
    draft.title = "Spots"
    draft.body = String(repeating: "b", count: 4_001)
    XCTAssertEqual(draft.problems()[.body], ForumRefusal.tooLong(4_000))
    draft.body = "ok"
    draft.mediaIDs = ["1", "2", "3", "4", "5"]
    XCTAssertNotNil(draft.problems()[.photos])
    draft.mediaIDs = ["1"]
    XCTAssertTrue(draft.problems().isEmpty)
    draft.kind = "tip"
    draft.mediaIDs = []
    draft.body = ""
    XCTAssertTrue(draft.problems().isEmpty)
    draft.kind = "scan"
    draft.title = ""
    XCTAssertEqual(draft.problems()[.photos], ForumRefusal.scan)
    XCTAssertNil(draft.problems()[.title])
  }

  func testPostRequestBodies() throws {
    var draft = ForumDraft()
    draft.title = "  Yellow leaves "
    draft.body = "Since Monday"
    draft.space = "pests"
    draft.condition = "pests"
    draft.mediaIDs = ["fm1"]
    let create = try json(CommunityAPI.createPost(draft, locale: "ru"))
    XCTAssertEqual(create["title"] as? String, "Yellow leaves")
    XCTAssertEqual(create["kind"] as? String, "question")
    XCTAssertEqual(create["training_consent"] as? Bool, false)
    XCTAssertEqual(create["media_ids"] as? [String], ["fm1"])
    XCTAssertNil(create["species"])
    XCTAssertNil(create["scan_token"])
    XCTAssertEqual(create["locale"] as? String, "ru")
    let edit = try CommunityAPI.editPost("fp1", draft)
    XCTAssertEqual(edit.httpMethod, "PATCH")
    XCTAssertEqual(edit.url?.path, "/api/community/posts/fp1")
    let editBody = try json(edit)
    XCTAssertEqual(Set(editBody.keys), ["title", "body", "space", "species", "condition"])
    draft.condition = nil
    XCTAssertEqual(try json(CommunityAPI.editPost("fp1", draft))["condition"] as? String, "")
  }

  func testAnswerDraft() throws {
    var draft = AnswerDraft()
    XCTAssertEqual(draft.problems()[.body], ForumRefusal.bodyRequired)
    draft.diagnosis = "pests"
    XCTAssertTrue(draft.problems().isEmpty)
    draft.steps = "Isolate\n\n  Wipe  \n" + (1...8).map(String.init).joined(separator: "\n")
    XCTAssertEqual(draft.stepList.count, 10)
    XCTAssertNotNil(draft.problems()[.steps])
    draft.steps = "Isolate\nWipe"
    draft.body = String(repeating: "x", count: 2_001)
    XCTAssertEqual(draft.problems()[.body], ForumRefusal.tooLong(2_000))
    draft.body = "Do this"
    draft.parentID = "fa1"
    let body = try json(CommunityAPI.answer("fp1", draft))
    XCTAssertEqual(body["steps"] as? [String], ["Isolate", "Wipe"])
    XCTAssertEqual(body["parent_id"] as? String, "fa1")
    XCTAssertEqual(body["training_consent"] as? Bool, false)
    let edit = try json(CommunityAPI.editAnswer("fa1", AnswerDraft()))
    XCTAssertEqual(Set(edit.keys), ["body", "steps", "diagnosis"])
  }

  // MARK: requests

  func testFeedAndSearchQueries() {
    var filter = FeedFilter()
    XCTAssertEqual(
      query(CommunityAPI.feed(filter)), ["tab": "all", "sort": "hot", "limit": "20"])
    filter.tab = .needsHelp
    filter.space = "pests"
    XCTAssertEqual(
      query(CommunityAPI.feed(filter, cursor: "MjA")),
      ["tab": "needs_help", "space": "pests", "cursor": "MjA", "limit": "20"])
    XCTAssertEqual(filter.activeCount, 2)
    XCTAssertTrue(FeedTab.following.needsAccount)
    var search = ForumSearch(text: "  мучнистый ", solvedOnly: true)
    XCTAssertTrue(search.runnable)
    XCTAssertEqual(
      query(CommunityAPI.search(search)), ["q": "мучнистый", "solved": "true", "limit": "20"])
    search.text = ""
    XCTAssertFalse(search.runnable)
    search.text = " a "
    XCTAssertFalse(search.runnable, "one letter is not a search, as on Android")
    search.condition = "pests"
    XCTAssertTrue(search.runnable)
    XCTAssertNil(query(CommunityAPI.search(search))["q"])
    search.condition = nil
    search.species = "Ficus elastica"
    XCTAssertTrue(search.runnable)
    XCTAssertEqual(query(CommunityAPI.search(search))["species"], "Ficus elastica")
  }

  func testRefusalsCarryAndroidsErrorText() {
    XCTAssertEqual(ForumRefusal(APIError.server(403, "muted")).key, .muted)
    XCTAssertEqual(ForumRefusal(APIError.server(409, "scan_already_posted")).key, .scanPosted)
    XCTAssertEqual(ForumRefusal(APIError.server(404, "post_not_found")).key, .notFound)
    XCTAssertEqual(ForumRefusal(APIError.quota).key, .quota)
    XCTAssertEqual(ForumRefusal(APIError.signInRequired).key, .signIn)
    XCTAssertEqual(ForumRefusal(URLError(.timedOut)).key, .offline)
    // Codes Android does not single out read as its generic error, the field stays.
    let steps = ForumRefusal(APIError.server(422, "too_many_steps"))
    XCTAssertEqual(steps.key, .generic)
    XCTAssertEqual(steps.field, .steps)
  }

  func testSafetyRequests() throws {
    let report = try CommunityAPI.report(
      ForumTarget(type: "answer", id: "fa1"), .privacy)
    XCTAssertEqual(report.url?.path, "/api/community/forum/report")
    XCTAssertEqual(
      try json(report) as NSDictionary,
      ["target_type": "answer", "target_id": "fa1", "reason": "privacy_or_impersonation"])
    XCTAssertEqual(ReportReason.allCases.count, 7)
    XCTAssertEqual(
      Set(ReportReason.allCases.map(\.rawValue)),
      [
        "sexual_content", "violence_or_threats", "hate_or_harassment", "illegal_or_dangerous",
        "spam_or_misleading", "privacy_or_impersonation", "other_rules_violation",
      ])
    XCTAssertEqual(CommunityAPI.unblock("cb1").httpMethod, "DELETE")
    let appeal = try json(CommunityAPI.appeal("ma1", text: String(repeating: "a", count: 900)))
    XCTAssertEqual((appeal["text"] as? String)?.count, ForumLimits.appeal)
    XCTAssertNil(try json(CommunityAPI.react("fa1", nil))["reaction"])
    XCTAssertEqual(try json(CommunityAPI.accept("fp1", "fa1"))["answer_id"] as? String, "fa1")
    XCTAssertEqual(try json(CommunityAPI.view(["a1234567", "a1234567"]))["scan_id"] as? String, "a1234567")
  }

  func testMediaAndAvatarURLs() {
    let upload = CommunityAPI.uploadMedia(Data([0xff, 0xd8]), scanToken: "tok")
    XCTAssertEqual(upload.httpMethod, "POST")
    XCTAssertTrue(upload.value(forHTTPHeaderField: "Content-Type")!.hasPrefix("multipart/form-data"))
    let text = String(decoding: upload.httpBody!, as: UTF8.self)
    XCTAssertTrue(text.contains("name=\"scan_token\""))
    XCTAssertTrue(text.contains("name=\"image\"; filename=\"photo.jpg\""))
    XCTAssertEqual(
      CommunityAPI.avatarURL(ForumAuthor(author_token: "ca1", avatar_version: 7))?.absoluteString,
      "https://pdis.arbuz.lol/api/community/avatars/ca1?v=7")
    XCTAssertNil(CommunityAPI.avatarURL(ForumAuthor(author_token: "ca1")))
    XCTAssertNil(CommunityAPI.thumbURL("../x"))
    XCTAssertEqual(
      CommunityAPI.mediaURL("fm1").absoluteString, "https://pdis.arbuz.lol/api/community/media/fm1")
  }

  // MARK: refusals

  func testRefusals() {
    XCTAssertEqual(ForumRefusal(APIError.server(403, "muted")).sanction, true)
    XCTAssertEqual(ForumRefusal(APIError.server(403, "banned")).phrase, ForumRefusal.banned)
    XCTAssertEqual(ForumRefusal(APIError.quota).phrase, ForumRefusal.quota)
    XCTAssertEqual(ForumRefusal(APIError.server(422, "title_required")).field, .title)
    XCTAssertEqual(ForumRefusal(APIError.server(422, "links_not_allowed_yet")).field, .body)
    XCTAssertEqual(ForumRefusal(APIError.server(422, "scan_image_mismatch")).field, .photos)
    XCTAssertEqual(ForumRefusal(APIError.server(422, nil)).phrase, ForumRefusal.invalid)
    XCTAssertEqual(ForumRefusal(APIError.signInRequired).phrase, ForumRefusal.signIn)
    XCTAssertEqual(ForumRefusal(URLError(.notConnectedToInternet)).phrase, ForumRefusal.offline)
    XCTAssertEqual(ForumRefusal(APIError.server(500, "x")).phrase, ForumRefusal.generic)
  }

  // MARK: activity

  func testActivityLedger() {
    let items = [
      ForumActivityItem(type: "answer_on_post", post_id: "fp1", answer_id: "fa1", created_at: 10),
      ForumActivityItem(type: "answer_on_post", post_id: "fp2", answer_id: "fa2", created_at: 20),
    ]
    var ledger = ActivityLedger()
    XCTAssertEqual(ledger.unread(items).count, 2)
    ledger.markSeen(post: "fp1", in: items)
    XCTAssertEqual(ledger.unread(items).map(\.post_id), ["fp2"])
    ledger.markSeen(post: "fp2", in: items)
    XCTAssertEqual(ledger, ActivityLedger(since: 20, seen: []))
    let round = try? JSONDecoder().decode(
      ActivityLedger.self, from: JSONEncoder().encode(ledger))
    XCTAssertEqual(round, ledger)
  }

  // MARK: map

  func testClusters() {
    func scan(_ id: String, _ lat: Double, _ lon: Double) -> CommunityScanItem {
      CommunityScanItem(scan_id: id, lat: lat, lon: lon)
    }
    let items = [
      scan("a", 52.2301, 21.0101), scan("b", 52.2302, 21.0102), scan("c", 52.30, 21.20),
      CommunityScanItem(scan_id: "nowhere"),
    ]
    // 0.4 degrees over 400 points: a 46 point cell is 0.046 degrees.
    let groups = MapClusters.group(items, latDelta: 0.4, lonDelta: 0.4, width: 400, height: 400)
    XCTAssertEqual(groups.map { $0.map(\.id) }, [["a", "b"], ["c"]])
    XCTAssertEqual(MapClusters.center(groups[0])?.lat ?? 0, 52.23015, accuracy: 1e-9)
    // Zoomed far out the same scans fall into one cell.
    XCTAssertEqual(
      MapClusters.group(items, latDelta: 40, lonDelta: 40, width: 400, height: 400).count, 1)
    XCTAssertTrue(MapClusters.showsMarkers(lonDelta: 0.3))
    XCTAssertFalse(MapClusters.showsMarkers(lonDelta: 3))
    let box = GeoBox(centerLat: 89, centerLon: 179, latDelta: 10, lonDelta: 10)
    XCTAssertEqual(box.maxLat, 90)
    XCTAssertEqual(box.maxLon, 180)
    XCTAssertEqual(query(CommunityAPI.map(box))["min_lat"], "84.0000")
  }

  func testCoarseLocation() {
    let location = CoarseLocation(lat: 52.229_76, lon: 21.011_78, country: "pl", city: "Warszawa")
    XCTAssertEqual(location.lat, 52.23)
    XCTAssertEqual(location.lon, 21.01)
    XCTAssertEqual(location.country, "PL")
    XCTAssertEqual(location.query["lat"], "52.23")
    XCTAssertNil(CoarseLocation(lat: 0, lon: 0, country: "Poland", city: "Łódź/Center").country)
    XCTAssertNil(CoarseLocation(lat: 0, lon: 0, city: "Łódź/Center").city)
    XCTAssertEqual(CoarseLocation(lat: 0, lon: 0, city: "Saint-Étienne").city, "Saint-Étienne")
    let nearby = query(CommunityAPI.nearby(scope: .worldwide, location: location))
    XCTAssertNil(nearby["lat"])
    XCTAssertEqual(query(CommunityAPI.nearby(scope: .nearby, location: location))["region"], "Warszawa")
  }

  // MARK: sharing

  func testShareCheck() {
    XCTAssertEqual(ScanShareCheck.of(Diagnosis(warnings: ["offline_aqua"])), .offline)
    XCTAssertEqual(ScanShareCheck.of(Diagnosis(class_name: "not_a_plant")), .notAPlant)
    XCTAssertEqual(ScanShareCheck.of(Diagnosis(class_name: "leaf_spot", abstained: true)), .uncertain)
    XCTAssertEqual(ScanShareCheck.of(Diagnosis(class_name: "leaf_spot", confidence: 0.9)), .noToken)
    XCTAssertNotNil(ScanShareCheck.noToken.explanation)
    struct Saved {
      var class_name: String? = "leaf_spot"
      var scan_id: String?
    }
    XCTAssertEqual(ScanShareCheck.token(in: Saved(scan_id: "0123456789abcdef0123456789abcdef")), "0123456789abcdef0123456789abcdef")
    XCTAssertNil(ScanShareCheck.token(in: Saved(scan_id: nil)))
    XCTAssertNil(ScanShareCheck.token(in: Saved(scan_id: "bad id with spaces")))
    XCTAssertNil(ScanShareCheck.token(in: Saved(scan_id: "short")))
  }

  func testShareRequest() {
    let share = ScanShare(token: "0123456789abcdef", disease: "leaf_spot", confidence: 0.91234)
    let location = CoarseLocation(lat: 52.2297, lon: 21.0122, country: "PL", city: "Warsaw")
    let request = CommunityAPI.shareScan(share, jpeg: Data([1, 2]), location: location, locale: "en")
    XCTAssertEqual(request.url?.path, "/api/community/scan")
    let text = String(decoding: request.httpBody!, as: UTF8.self)
    for part in ["scan_id", "disease", "confidence", "country", "region", "lat", "lon", "locale", "image"] {
      XCTAssertTrue(text.contains("name=\"\(part)\""), part)
    }
    XCTAssertTrue(text.contains("52.23\r\n"))
    XCTAssertFalse(text.contains("52.2297"))
    let private_ = String(
      decoding: CommunityAPI.shareScan(share, jpeg: Data(), location: nil, locale: "en").httpBody!,
      as: UTF8.self)
    XCTAssertFalse(private_.contains("name=\"lat\""))
    XCTAssertFalse(private_.contains("name=\"country\""))
  }
}
