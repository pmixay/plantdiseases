import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A bilingual UI text decided outside the views. Screens show it with `s.t(phrase)`.
struct Phrase: Equatable {
  let en: String
  let ru: String
  init(_ en: String, _ ru: String) {
    self.en = en
    self.ru = ru
  }
  func text(ru russian: Bool) -> String { russian ? ru : en }
}

/// The server's limits (`server/community_forum.py`, `routes_forum.py`,
/// `community_moderation.py`). Text longer than these is cut by the server, so the
/// composer refuses it instead.
enum ForumLimits {
  static let title = 140
  static let postBody = 4_000
  static let answerBody = 2_000
  static let step = 200
  static let steps = 8
  static let postPhotos = 4
  static let answerPhotos = 3
  static let species = 80
  static let appeal = 500
  static let pageSize = 20
}

// MARK: feed filters and search

enum FeedTab: String, CaseIterable, Identifiable {
  case all, needsHelp = "needs_help", solved, mine, following
  var id: String { rawValue }
  /// `mine` and `following` answer 401 for a guest.
  var needsAccount: Bool { self == .mine || self == .following }
}

enum FeedSort: String, CaseIterable, Identifiable {
  case hot, new, top
  var id: String { rawValue }
}

struct FeedFilter: Equatable {
  var tab = FeedTab.all
  var sort = FeedSort.hot
  var space: String?
  /// Filters that differ from the default, as Android counts them on its Filters chip.
  var activeCount: Int {
    (tab != .all ? 1 : 0) + (space != nil ? 1 : 0) + (sort != .hot && tab != .needsHelp ? 1 : 0)
  }
}

struct ForumSearch: Equatable {
  var text = ""
  var solvedOnly = false
  var withPhotos = false
  var condition: String?
  var space: String?
  /// "Search with your last scan" sends the scan's species with its condition.
  var species: String?
  /// Words count from two letters, as on Android (`MIN_QUERY`).
  static let minimumQuery = 2
  /// Android searches only with at least two letters, a condition or a species; the server
  /// refuses a search with none of them (`query_required`).
  var runnable: Bool {
    query != nil || condition != nil || species != nil
  }
  /// The words sent as `q`, when there are enough of them.
  var query: String? {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.count >= Self.minimumQuery ? String(clean.prefix(200)) : nil
  }
}

// MARK: lists

/// Reducers of the post and answer lists: paging, visibility, blocks and likes.
enum ForumList {
  /// Whether a post belongs on screen: visible, or the viewer's own post hidden while a
  /// moderator reviews it (the server sends those only to their author), and not by an
  /// author the viewer blocked.
  static func shows(_ post: ForumPost, blocked: Set<String>) -> Bool {
    if let token = post.author?.author_token, blocked.contains(token) { return false }
    return post.visible || (post.state == "hidden" && post.mine)
  }

  /// Appends a page. Posts already on screen keep their place and take the fresh copy;
  /// nothing appears twice.
  static func merge(_ current: [ForumPost], _ page: [ForumPost], blocked: Set<String>)
    -> [ForumPost]
  {
    var result = current
    var index = [String: Int]()
    for (i, post) in result.enumerated() { index[post.id] = i }
    for post in page where shows(post, blocked: blocked) {
      if let i = index[post.id] {
        result[i] = post
      } else {
        index[post.id] = result.count
        result.append(post)
      }
    }
    return result.filter { shows($0, blocked: blocked) }
  }

  /// The answers left after a block: the blocked author's answers go with every reply
  /// under them, as the server drops them (`_answers_for`). A removed answer stays only
  /// while a reply under it is still shown.
  static func answers(_ answers: [ForumAnswer], blocked: Set<String>) -> [ForumAnswer] {
    var dropped = Set<String>()
    var kept = [ForumAnswer]()
    for answer in answers {
      let blockedAuthor = answer.author?.author_token.map { blocked.contains($0) } ?? false
      if blockedAuthor || (answer.parent_id.map { dropped.contains($0) } ?? false) {
        dropped.insert(answer.id)
      } else {
        kept.append(answer)
      }
    }
    var needed = Set<String>()
    for answer in kept where answer.visible {
      if let parent = answer.parent_id { needed.insert(parent) }
    }
    // Removed answers are only scaffolding for their replies; walk up so a chain of
    // removed parents survives exactly while something visible hangs under it.
    var changed = true
    while changed {
      changed = false
      for answer in kept where !answer.visible && needed.contains(answer.id) {
        if let parent = answer.parent_id, !needed.contains(parent) {
          needed.insert(parent)
          changed = true
        }
      }
    }
    return kept.filter { $0.visible || needed.contains($0.id) }
  }

  static func updating(_ posts: [ForumPost], _ id: String, _ change: (inout ForumPost) -> Void)
    -> [ForumPost]
  {
    posts.map { post in
      guard post.id == id else { return post }
      var copy = post
      change(&copy)
      return copy
    }
  }
}

/// A like shown at once and put back if the server refuses it.
struct LikeState: Equatable {
  var liked: Bool
  var count: Int
  func toggled() -> LikeState {
    LikeState(liked: !liked, count: max(0, count + (liked ? -1 : 1)))
  }
}

extension ForumPost {
  var likeState: LikeState {
    get { LikeState(liked: liked_by_me ?? false, count: like_count ?? 0) }
    set {
      liked_by_me = newValue.liked
      like_count = newValue.count
    }
  }
  /// A guest may tap it (to be asked to sign in); a member never likes their own post.
  var likable: Bool { !mine && visible }
}

/// An answer's reaction: like, not helpful (the only downvote), or none.
struct ReactionState: Equatable {
  var mine: String?
  var likes: Int
  var notHelpful: Int

  /// Tapping the reaction already chosen clears it; another one replaces it.
  func tapping(_ reaction: String) -> ReactionState {
    var next = self
    if mine == "like" { next.likes = max(0, likes - 1) }
    if mine == "not_helpful" { next.notHelpful = max(0, notHelpful - 1) }
    if mine == reaction {
      next.mine = nil
    } else {
      next.mine = reaction
      if reaction == "like" { next.likes += 1 } else { next.notHelpful += 1 }
    }
    return next
  }
}

extension ForumAnswer {
  var reactionState: ReactionState {
    get {
      ReactionState(mine: my_reaction, likes: like_count ?? 0, notHelpful: not_helpful_count ?? 0)
    }
    set {
      my_reaction = newValue.mine
      like_count = newValue.likes
      not_helpful_count = newValue.notHelpful
    }
  }
}

// MARK: drafts

enum ForumField: String, Hashable {
  case title, body, photos, space, species, condition, steps, form
}

/// A post being written. It outlives the sheet, so leaving and coming back keeps it.
struct ForumDraft: Equatable {
  var kind = "question"
  var title = ""
  var body = ""
  var space = "general"
  var species = ""
  var condition: String?
  var mediaIDs = [String]()
  /// The server's analysis token of an attached scan; its photo is `mediaIDs[0]`.
  var scanToken: String?
  var parentPostID: String?

  var isEmpty: Bool {
    title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && mediaIDs.isEmpty
      && species.isEmpty && condition == nil && scanToken == nil
  }

  private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var cleanBody: String { body.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var cleanSpecies: String { species.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// What stops publishing, per field. `editing` checks only what an edit sends.
  func problems(editing: Bool = false) -> [ForumField: Phrase] {
    var found = [ForumField: Phrase]()
    if cleanTitle.isEmpty && kind != "scan" {
      found[.title] = ForumRefusal.titleRequired
    } else if cleanTitle.count > ForumLimits.title {
      found[.title] = ForumRefusal.tooLong(ForumLimits.title)
    }
    if cleanBody.count > ForumLimits.postBody {
      found[.body] = ForumRefusal.tooLong(ForumLimits.postBody)
    }
    if cleanSpecies.count > ForumLimits.species {
      found[.species] = ForumRefusal.tooLong(ForumLimits.species)
    }
    if editing { return found }
    if mediaIDs.count > ForumLimits.postPhotos {
      found[.photos] = Phrase(
        "Up to \(ForumLimits.postPhotos) photos.", "Не больше \(ForumLimits.postPhotos) фото.")
    }
    if ["question", "recovery"].contains(kind) && cleanBody.isEmpty && mediaIDs.isEmpty
      && found[.body] == nil
    {
      found[.body] = ForumRefusal.bodyRequired
    }
    if kind == "scan" && scanToken == nil { found[.photos] = ForumRefusal.scan }
    if kind == "recovery" && parentPostID == nil { found[.form] = ForumRefusal.generic }
    return found
  }

  /// The body of `POST /community/posts`. Photos are not offered for training here:
  /// `training_consent` stays false, as everywhere in the iPhone app.
  func createBody(locale: String) -> [String: Any] {
    var body: [String: Any] = [
      "kind": kind, "title": cleanTitle, "body": cleanBody, "space": space,
      "urgent": false, "media_ids": mediaIDs, "training_consent": false, "locale": locale,
    ]
    if !cleanSpecies.isEmpty { body["species"] = cleanSpecies }
    if let condition { body["condition"] = condition }
    if let scanToken { body["scan_token"] = scanToken }
    if let parentPostID { body["parent_post_id"] = parentPostID }
    return body
  }

  /// The body of `PATCH /community/posts/{id}`: text and tags only. An empty species or
  /// condition clears it on the server.
  func editBody() -> [String: Any] {
    [
      "title": cleanTitle, "body": cleanBody, "space": space, "species": cleanSpecies,
      "condition": condition ?? "",
    ]
  }

  init() {}

  init(editing post: ForumPost) {
    kind = post.postKind
    title = post.title ?? ""
    body = post.body ?? ""
    space = post.space ?? "general"
    species = post.species ?? ""
    condition = post.condition
  }
}

/// An answer being written under a post.
struct AnswerDraft: Equatable {
  var body = ""
  /// One step per line.
  var steps = ""
  var diagnosis: String?
  var mediaIDs = [String]()
  var parentID: String?

  var stepList: [String] {
    steps.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  private var cleanBody: String { body.trimmingCharacters(in: .whitespacesAndNewlines) }

  var isEmpty: Bool { cleanBody.isEmpty && stepList.isEmpty && mediaIDs.isEmpty && diagnosis == nil }

  func problems() -> [ForumField: Phrase] {
    var found = [ForumField: Phrase]()
    if isEmpty { found[.body] = ForumRefusal.bodyRequired }
    if cleanBody.count > ForumLimits.answerBody {
      found[.body] = ForumRefusal.tooLong(ForumLimits.answerBody)
    }
    let list = stepList
    if list.count > ForumLimits.steps {
      found[.steps] = Phrase(
        "Up to \(ForumLimits.steps) steps.", "Не больше \(ForumLimits.steps) шагов.")
    } else if list.contains(where: { $0.count > ForumLimits.step }) {
      found[.steps] = ForumRefusal.tooLong(ForumLimits.step)
    }
    if mediaIDs.count > ForumLimits.answerPhotos {
      found[.photos] = Phrase(
        "Up to \(ForumLimits.answerPhotos) photos.", "Не больше \(ForumLimits.answerPhotos) фото.")
    }
    return found
  }

  func createBody() -> [String: Any] {
    var body: [String: Any] = [
      "body": cleanBody, "steps": stepList, "media_ids": mediaIDs, "training_consent": false,
    ]
    if let diagnosis { body["diagnosis"] = diagnosis }
    if let parentID { body["parent_id"] = parentID }
    return body
  }

  func editBody() -> [String: Any] {
    ["body": cleanBody, "steps": stepList, "diagnosis": diagnosis ?? ""]
  }

  init() {}

  init(editing answer: ForumAnswer) {
    body = answer.body ?? ""
    steps = (answer.steps ?? []).joined(separator: "\n")
    diagnosis = answer.diagnosis
  }
}

// MARK: refusals

/// A refused community request, put into words and pinned to the field it is about.
struct ForumRefusal: Equatable {
  let field: ForumField
  let phrase: Phrase
  /// Muted or banned: the member cannot take part for now.
  var sanction = false
  /// The Android error text for this refusal (`ForumUi.errorMessage`): the screens show
  /// that string, so a code Android does not single out reads as its generic error.
  var key: ForumErrorKey = .generic

  static let generic = Phrase(
    "Something went wrong. Try again.", "Что-то пошло не так. Попробуйте ещё раз.")
  static let offline = Phrase(
    "Can't reach the server. Check your connection.", "Нет связи с сервером. Проверьте подключение.")
  static let signIn = Phrase(
    "Sign in to take part in the community.", "Войдите, чтобы участвовать в сообществе.")
  static let quota = Phrase(
    "You've reached today's limit. Try again tomorrow.",
    "Дневной лимит исчерпан. Попробуйте завтра.")
  static let titleRequired = Phrase("Add a title.", "Добавьте заголовок.")
  static let bodyRequired = Phrase(
    "Write something or add a photo.", "Напишите что-нибудь или добавьте фото.")
  static let scan = Phrase(
    "This scan can't be attached. Scan the plant again and try once more.",
    "Скан не удалось прикрепить. Отсканируйте растение заново и попробуйте ещё раз.")
  static let image = Phrase(
    "This photo can't be used. Try another one.", "Это фото не подходит. Попробуйте другое.")
  static let muted = Phrase(
    "You are muted for now, so you can't post or answer. You can still like and report.",
    "Пока вы не можете публиковать и отвечать. Ставить отметки и жаловаться можно.")
  static let banned = Phrase(
    "Your account can't take part in the community. You can appeal from Notifications (the bell on Home).",
    "Ваш аккаунт не может участвовать в сообществе. Подать апелляцию можно в уведомлениях (колокольчик на главной).")
  static let invalid = Phrase(
    "Check the highlighted fields and try again.", "Проверьте отмеченные поля и повторите.")

  static func tooLong(_ limit: Int) -> Phrase {
    Phrase("Keep it under \(limit) characters.", "Не больше \(limit) символов.")
  }

  init(
    field: ForumField = .form, phrase: Phrase, sanction: Bool = false,
    key: ForumErrorKey = .generic
  ) {
    self.field = field
    self.phrase = phrase
    self.sanction = sanction
    self.key = key
  }

  /// Maps any failure of a community call. Codes are the server's `detail` strings
  /// (`ForumError` codes in `community_forum.py` and `community_moderation.py`).
  init(_ error: Error) {
    if error is URLError {
      self.init(phrase: Self.offline, key: .offline)
      return
    }
    guard let api = error as? APIError else {
      self.init(phrase: Self.generic)
      return
    }
    switch api {
    case .signInRequired: self.init(phrase: Self.signIn, key: .signIn)
    // 429: the daily write budget, the report limit or the shared-scan quota.
    case .quota: self.init(phrase: Self.quota, key: .quota)
    case .server(let status, let code):
      self = Self.of(code: code, status: status)
      self.key = ForumErrorKey.of(code: code)
    default: self.init(phrase: Self.generic)
    }
  }

  static func of(code: String?, status: Int) -> ForumRefusal {
    switch code {
    case "muted": return ForumRefusal(phrase: muted, sanction: true)
    case "banned": return ForumRefusal(phrase: banned, sanction: true)
    case "daily_quota_reached", "report_limit": return ForumRefusal(phrase: quota)
    case "title_required": return ForumRefusal(field: .title, phrase: titleRequired)
    case "body_required", "body_or_photo_required":
      return ForumRefusal(field: .body, phrase: bodyRequired)
    case "links_not_allowed_yet":
      return ForumRefusal(
        field: .body,
        phrase: Phrase(
          "Links are allowed after your first week in the community.",
          "Ссылки можно добавлять после первой недели в сообществе."))
    case "blocked_terms":
      return ForumRefusal(
        field: .body,
        phrase: Phrase(
          "This text contains words that aren't allowed here.", "В тексте есть недопустимые слова."
        ))
    case "too_many_steps":
      return ForumRefusal(
        field: .steps,
        phrase: Phrase(
          "Up to \(ForumLimits.steps) steps.", "Не больше \(ForumLimits.steps) шагов."))
    case "image_not_allowed", "invalid_image", "unsupported_image_type", "media_not_found",
      "too_many_photos":
      return ForumRefusal(field: .photos, phrase: image)
    case "scan_unknown", "scan_image_mismatch", "scan_taken", "scan_photo_required",
      "scan_required":
      return ForumRefusal(field: .photos, phrase: scan)
    case "scan_already_posted":
      return ForumRefusal(
        field: .photos,
        phrase: Phrase("This scan is already posted.", "Этот скан уже опубликован."))
    case "invalid_space": return ForumRefusal(field: .space, phrase: generic)
    case "invalid_label", "unknown_label": return ForumRefusal(field: .condition, phrase: generic)
    case "level_required":
      return ForumRefusal(
        phrase: Phrase(
          "Marking answers as not helpful unlocks at level 2 (Sprout).",
          "Отмечать ответы как «Не помогло» можно со 2-го уровня («Росток»)."))
    case "post_locked":
      return ForumRefusal(
        phrase: Phrase(
          "Answers are closed on this post.", "Ответы на эту публикацию закрыты."))
    case "post_not_found", "answer_not_found", "parent_not_found", "target_not_found":
      return ForumRefusal(
        phrase: Phrase(
          "This post is no longer available.", "Эта публикация больше недоступна."))
    case "blocked_interaction":
      return ForumRefusal(
        phrase: Phrase(
          "You can't interact with this person.", "Вы не можете взаимодействовать с этим человеком."
        ))
    case "self_like", "self_reaction", "self_accept", "self_target":
      return ForumRefusal(
        phrase: Phrase(
          "You can't do that on your own post or answer.",
          "Это нельзя сделать со своей публикацией или ответом."))
    case "not_author":
      return ForumRefusal(
        phrase: Phrase(
          "Only the author can change this.", "Изменить это может только автор."))
    case "account_deleted":
      return ForumRefusal(
        phrase: Phrase("This account is being deleted.", "Этот аккаунт удаляется."))
    case "already_appealed":
      return ForumRefusal(
        phrase: Phrase(
          "You've already appealed this decision.", "Вы уже обжаловали это решение."))
    case "appeal_window_closed":
      return ForumRefusal(
        phrase: Phrase(
          "This decision can no longer be appealed.", "Это решение уже нельзя обжаловать."))
    case "block_limit":
      return ForumRefusal(
        phrase: Phrase(
          "You've blocked the most authors you can. Unblock someone first.",
          "Достигнут предел блокировок. Сначала разблокируйте кого-нибудь."))
    case "target_not_blockable", "target_not_reportable":
      return ForumRefusal(
        phrase: Phrase("This can't be done here.", "Здесь это сделать нельзя."))
    default:
      // Pydantic's own 422 carries a list, not a code: a field the server refused.
      return ForumRefusal(phrase: status == 422 && code == nil ? invalid : generic)
    }
  }
}

/// Android's error texts for a community call (`ForumUi.errorRes`). Each case is one
/// `forum_error_*` string (or `community_sign_in_required`).
enum ForumErrorKey: Equatable {
  case generic, offline, signIn, muted, banned, levelRequired, links, blockedTerms, image, quota
  case locked, notFound, blocked, selfAction, titleRequired, bodyRequired, scanPosted, scan
  case accountDeleted, forbidden, rolesUnavailable, alreadyAppealed, sameModerator

  /// The server's `detail` code as Android maps it.
  static func of(code: String?) -> ForumErrorKey {
    switch code {
    case "muted": return .muted
    case "banned": return .banned
    case "level_required": return .levelRequired
    case "links_not_allowed_yet": return .links
    case "blocked_terms": return .blockedTerms
    case "image_not_allowed", "invalid_image": return .image
    case "daily_quota_reached", "report_limit": return .quota
    case "post_locked": return .locked
    case "post_not_found", "answer_not_found": return .notFound
    case "blocked_interaction": return .blocked
    case "self_like", "self_reaction", "self_accept", "self_target": return .selfAction
    case "title_required": return .titleRequired
    case "body_required", "body_or_photo_required": return .bodyRequired
    case "scan_already_posted": return .scanPosted
    case "scan_unknown", "scan_image_mismatch", "scan_taken", "scan_photo_required": return .scan
    case "account_deleted": return .accountDeleted
    case "forbidden", "admin_required", "global_moderator_required": return .forbidden
    case "roles_unavailable": return .rolesUnavailable
    case "already_appealed": return .alreadyAppealed
    case "same_moderator": return .sameModerator
    default: return .generic
    }
  }
}

// MARK: report reasons

/// The fixed report reasons (`REPORT_REASONS`); no free text is sent.
enum ReportReason: String, CaseIterable, Identifiable {
  case spam = "spam_or_misleading"
  case harassment = "hate_or_harassment"
  case violence = "violence_or_threats"
  case sexual = "sexual_content"
  case dangerous = "illegal_or_dangerous"
  case privacy = "privacy_or_impersonation"
  case other = "other_rules_violation"
  var id: String { rawValue }
}

// MARK: activity

/// Which answers the member has seen. The server lists activity newer than `since`;
/// answers opened since then are remembered one by one until everything is seen.
struct ActivityLedger: Codable, Equatable {
  var since = 0
  var seen = Set<String>()

  func unread(_ items: [ForumActivityItem]) -> [ForumActivityItem] {
    items.filter { $0.created_at > since && !seen.contains($0.id) }
  }

  /// The member opened a thread: its activity is read.
  mutating func markSeen(post: String, in items: [ForumActivityItem]) {
    for item in items where item.post_id == post { seen.insert(item.id) }
    if unread(items).isEmpty { markAll(items) }
  }

  mutating func markAll(_ items: [ForumActivityItem]) {
    since = max(since, items.map(\.created_at).max() ?? since)
    seen = []
  }
}

// MARK: map

enum MapClusters {
  /// Below this span (degrees of longitude on screen) the map shows single scans, above
  /// it the k-anonymous heat cells. About zoom 11 on a phone, as on Android.
  static let markerSpan = 0.5

  static func showsMarkers(lonDelta: Double) -> Bool { lonDelta <= markerSpan }

  /// Groups scans that would overlap on screen: a fixed grid of `cell` points, converted
  /// to degrees for the visible span. Groups keep the server's order.
  static func group(
    _ items: [CommunityScanItem], latDelta: Double, lonDelta: Double,
    width: Double, height: Double, cell: Double = 46
  ) -> [[CommunityScanItem]] {
    guard width > 0, height > 0 else { return [] }
    let cellLat = max(latDelta * cell / height, 1e-6)
    let cellLon = max(lonDelta * cell / width, 1e-6)
    var order = [String]()
    var buckets = [String: [CommunityScanItem]]()
    for item in items {
      guard let lat = item.lat, let lon = item.lon else { continue }
      let key = "\(Int((lat / cellLat).rounded(.down))):\(Int((lon / cellLon).rounded(.down)))"
      if buckets[key] == nil { order.append(key) }
      buckets[key, default: []].append(item)
    }
    return order.compactMap { buckets[$0] }
  }

  static func center(_ group: [CommunityScanItem]) -> (lat: Double, lon: Double)? {
    let points = group.compactMap { item -> (Double, Double)? in
      guard let lat = item.lat, let lon = item.lon else { return nil }
      return (lat, lon)
    }
    guard !points.isEmpty else { return nil }
    let n = Double(points.count)
    return (points.map(\.0).reduce(0, +) / n, points.map(\.1).reduce(0, +) / n)
  }

  /// 0 for the sparsest cell, 1 for the densest.
  static func heat(_ cell: CommunityHeatCell, max: Int?) -> Double {
    let top = Double(Swift.max(1, max ?? 1))
    return Swift.min(1, Swift.max(0, Double(cell.count) / top))
  }
}

// MARK: sharing a scan

/// A scan that can be published to the community map.
struct ScanShare: Equatable {
  /// The analysis token `/api/analyze` returned as `scan_id`.
  let token: String
  let disease: String
  let confidence: Double?
}

enum ScanShareCheck: Equatable {
  case ready(ScanShare)
  /// Checked on the phone (Aqua): the server never saw it.
  case offline
  /// The result was an abstention: there is no diagnosis to share.
  case uncertain
  case notAPlant
  /// No server token was kept with the scan.
  case noToken

  static func of(_ result: Diagnosis) -> ScanShareCheck {
    if result.offline { return .offline }
    if result.reason == "not_a_plant" || result.class_name == "not_a_plant" { return .notAPlant }
    guard result.reason == nil, let disease = result.class_name,
      Diagnosis.labels.contains(disease)
    else { return .uncertain }
    guard let token = token(in: result) else { return .noToken }
    return .ready(
      ScanShare(token: token, disease: disease, confidence: result.confidence.map(Double.init)))
  }

  /// The server's analysis token, when the saved diagnosis carries one (`scan_id`).
  /// Read by name so the share keeps working however the field is declared.
  static func token(in result: Any) -> String? {
    for child in Mirror(reflecting: result).children where child.label == "scan_id" {
      if let value = child.value as? String {
        let token = value.trimmingCharacters(in: .whitespaces)
        if token.count >= 8 && token.count <= 128
          && token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        {
          return token
        }
      }
    }
    return nil
  }

  var explanation: Phrase? {
    switch self {
    case .ready: return nil
    case .offline:
      return Phrase(
        "Scans checked on this phone stay private and can't be shared.",
        "Сканы, проверенные на телефоне, остаются личными, ими нельзя поделиться.")
    case .uncertain:
      return Phrase(
        "Only a confident diagnosis can be shared.", "Поделиться можно только уверенным диагнозом.")
    case .notAPlant:
      return Phrase(
        "Photos without a plant are not shared.", "Фото без растения не публикуются.")
    case .noToken:
      return Phrase(
        "This scan can't be shared. Scan the plant again online to share it.",
        "Этим сканом нельзя поделиться. Отсканируйте растение онлайн ещё раз.")
    }
  }
}
