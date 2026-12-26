import Foundation

// The notification centre (Android's NotificationsActivity over its `notifications` table):
// every reminder that came due, Community answers on the member's posts and moderators'
// decisions, each stored once as a row with its own read state. The iPhone has no push, so
// the rows are what the app itself finds when the screen opens: due care reminders from the
// garden and the Community activity the server reports.

/// One row of the notification centre. Titles and bodies are stored as shown, in the
/// language of the moment they were recorded, as Android stores them.
struct NotificationEntry: Codable, Equatable, Identifiable {
  /// Stable key of the event, so the same event is never stored twice.
  var id: String
  /// `forum_answer`, `forum_accepted`, `forum_decision`, `reminder`, `garden`, `community`.
  var type: String
  var title: String
  var body: String
  /// `forum_post:<post>[:<answer>]`, `forum_decision:<action>` or `plant:<uuid>`.
  var deeplink: String?
  var createdAt: Date
  var readAt: Date?

  var unread: Bool { readAt == nil }
}

struct NotificationsLog: Codable, Equatable {
  var entries = [NotificationEntry]()
  /// The newest Community event already stored, in epoch seconds
  /// (`ForumNotificationSync.KEY_WATERMARK`): dismissed answers never come back.
  var forumWatermark = 0
  /// Keys of reminder rows the member removed, so a reminder that is still due is not
  /// recorded again. Oldest first, capped.
  var dismissed = [String]()

  static let dismissedLimit = 500

  init() {}

  /// Adds a row unless its key is already stored or was dismissed.
  @discardableResult
  mutating func insert(_ entry: NotificationEntry) -> Bool {
    guard !entries.contains(where: { $0.id == entry.id }), !dismissed.contains(entry.id) else {
      return false
    }
    entries.append(entry)
    return true
  }

  /// Unread rows ("New") and read rows ("Earlier"), each newest first.
  var sections: (unread: [NotificationEntry], read: [NotificationEntry]) { sections(keepingNew: []) }

  /// The sections with the rows in `kept` under "New" even once read: a decision opened in
  /// place stays where it was while the screen is open (`NotificationsAdapter.keptNew`).
  func sections(keepingNew kept: Set<String>) -> (unread: [NotificationEntry], read: [NotificationEntry]) {
    let sorted = entries.sorted { $0.createdAt > $1.createdAt }
    let isNew = { (entry: NotificationEntry) in entry.unread || kept.contains(entry.id) }
    return (sorted.filter(isNew), sorted.filter { !isNew($0) })
  }

  var unreadCount: Int { entries.filter(\.unread).count }

  mutating func markRead(_ id: String, at now: Date = Date()) {
    guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].unread else { return }
    entries[index].readAt = now
  }

  mutating func markAllRead(at now: Date = Date()) {
    for index in entries.indices where entries[index].unread { entries[index].readAt = now }
  }

  /// Swipe to dismiss one row.
  mutating func delete(_ id: String) {
    entries.removeAll { $0.id == id }
    remember([id])
  }

  /// "Clear all": the list empties; the events themselves stay where they are.
  mutating func clear() {
    remember(entries.map(\.id))
    entries.removeAll()
  }

  private mutating func remember(_ ids: [String]) {
    let reminders = ids.filter { $0.hasPrefix(NotificationsPlan.reminderPrefix) }
    dismissed.append(contentsOf: reminders.filter { !dismissed.contains($0) })
    if dismissed.count > Self.dismissedLimit {
      dismissed.removeFirst(dismissed.count - Self.dismissedLimit)
    }
  }
}

/// What to store, free of the UI so it can be tested: Android's `ForumNotificationSync.Plan`
/// and the reminder rows of `PlantReminderWorker`. Texts are Android string resources by
/// name, resolved by the app.
enum NotificationsPlan {
  static let typeAnswer = "forum_answer"
  static let typeAccepted = "forum_accepted"
  static let typeDecision = "forum_decision"
  static let typeReminder = "reminder"
  static let linkPost = "forum_post"
  static let linkDecision = "forum_decision"
  static let reminderPrefix = "reminder."
  /// On the first import, history older than a week arrives already read.
  static let firstImportUnread = 7 * 24 * 60 * 60

  /// One format argument: a plain value or another string resource.
  enum Argument: Equatable {
    case text(String)
    case resource(String)
  }

  /// A string resource and its arguments. An empty name is plain text: the one argument
  /// as it is (the member's own note on a reminder).
  struct Text: Equatable {
    var name: String
    var arguments = [Argument]()

    static func plain(_ text: String) -> Text { Text(name: "", arguments: [.text(text)]) }
  }

  struct Event: Equatable {
    var id: String
    var type: String
    var title: Text
    var body: Text
    var deeplink: String
    /// Epoch seconds.
    var createdAt: Int
  }

  /// `forum_post:<post>` or `forum_post:<post>:<answer>`.
  static func postLink(_ post: String, answer: String?) -> String {
    guard let answer, !answer.isEmpty else { return linkPost + ":" + post }
    return linkPost + ":" + post + ":" + answer
  }

  /// New Community events after the watermark, oldest first.
  static func forumEvents(
    activity: [ForumActivityItem], decisions: [ModNotice], watermark: Int
  ) -> [Event] {
    let answers = activity.filter { $0.created_at > watermark }.map { item -> Event in
      let title: String
      switch item.type {
      case "answer_accepted": title = "forum_notif_accepted_title"
      case "reply_to_answer": title = "forum_notif_reply_title"
      default: title = "forum_notif_answer_title"
      }
      return Event(
        id: "forum." + item.id,
        type: item.type == "answer_accepted" ? typeAccepted : typeAnswer,
        title: Text(name: title), body: activityText(item),
        deeplink: postLink(item.post_id, answer: item.answer_id), createdAt: item.created_at)
    }
    let moderation = decisions.compactMap { notice -> Event? in
      guard let created = notice.created_at, created > watermark else { return nil }
      return Event(
        id: "decision." + notice.action_id, type: typeDecision,
        title: Text(name: "forum_decision_title"), body: decisionText(notice),
        deeplink: linkDecision + ":" + notice.action_id, createdAt: created)
    }
    return (answers + moderation).sorted { $0.createdAt < $1.createdAt }
  }

  private static func activityText(_ item: ForumActivityItem) -> Text {
    let title = item.post_title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let post: Argument = title.isEmpty ? .resource("forum_kind_scan") : .text(title)
    let nickname = Argument.text(item.nickname ?? "")
    switch item.type {
    case "answer_accepted": return Text(name: "forum_activity_accepted", arguments: [post])
    case "reply_to_answer": return Text(name: "forum_activity_reply", arguments: [nickname, post])
    default: return Text(name: "forum_activity_answer", arguments: [nickname, post])
    }
  }

  /// `ForumUi.MOD_REASONS`.
  static let reasons: [String: String] = [
    "spam": "mod_reason_spam", "harassment": "mod_reason_harassment",
    "dangerous_advice": "mod_reason_dangerous_advice", "off_topic": "mod_reason_off_topic",
    "inappropriate_image": "mod_reason_inappropriate_image", "privacy": "mod_reason_privacy",
    "duplicate": "mod_reason_duplicate", "other_rules": "mod_reason_other",
  ]

  /// `ForumUi.modNoticeHeading`: "Your post was removed: Spam".
  static func decisionText(_ notice: ModNotice) -> Text {
    let action: String
    switch notice.action {
    case "remove":
      action = notice.target_type == "answer" ? "mod_notice_answer_removed" : "mod_notice_post_removed"
    case "hide_auto": action = "mod_notice_hidden"
    case "warn": action = "mod_notice_warned"
    case "mute": action = "mod_notice_muted"
    case "ban": action = "mod_notice_ban"
    case "lock": action = "mod_notice_locked"
    case "move": action = "mod_notice_moved"
    default: action = "mod_action_other"
    }
    let reason = reasons[notice.reason_code ?? ""] ?? "mod_reason_reports"
    return Text(name: "mod_notice_heading", arguments: [.resource(action), .resource(reason)])
  }

  /// The action id of a `forum_decision:<action>` deeplink (`ForumNotificationSync.decisionId`).
  static func decisionID(_ deeplink: String?) -> String? {
    guard case .decision(let id) = target(deeplink) else { return nil }
    return id
  }

  /// The decision an active mute or ban shows on: the newest mute or ban.
  static func sanctionHolder(_ decisions: [ModNotice]) -> String? {
    decisions.filter { $0.action == "mute" || $0.action == "ban" }
      .max { ($0.created_at ?? 0) < ($1.created_at ?? 0) }?.action_id
  }

  /// Whether an event recorded now arrives already read: only on the first import, for
  /// history older than a week.
  static func arrivesRead(createdAt: Int, watermark: Int, now: Int) -> Bool {
    watermark == 0 && now - createdAt > firstImportUnread
  }

  /// The care reminders of the garden that are due by `now` and asked for a notification:
  /// watering and feeding with their reminder on, the plant's own reminders with
  /// notifications on. One row per due occurrence (`PlantReminderWorker`'s titles).
  static func reminderEvents(
    _ garden: Garden, now: Date, calendar: Calendar = .current, russian: Bool
  ) -> [Event] {
    var events = [Event]()
    for plant in garden.plants {
      let custom = Dictionary(
        (plant.reminders ?? []).map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
      for job in plant.careJobs(russian: russian) where job.enabled {
        let item = custom[job.id]
        switch job.id {
        case ReminderPresets.watering: guard plant.wateringReminder == true else { continue }
        case ReminderPresets.fertilize: guard plant.feedingReminder == true else { continue }
        default: guard let item, item.notify else { continue }
        }
        let due = CareQueue.dueAt(job, occurrence: 0, calendar: calendar)
        guard due <= now else { continue }
        let seconds = Int(due.timeIntervalSince1970)
        let label = item?.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let display = ReminderPresets.displayLabel(label: item?.label, type: job.type, russian: russian)
        let title: Text
        if !label.isEmpty {
          title = Text(name: "reminder_notif_generic", arguments: [.text(label), .text(plant.name)])
        } else if job.type == ReminderPresets.watering {
          title = Text(name: "reminder_notif_watering", arguments: [.text(plant.name)])
        } else if job.type == ReminderPresets.check {
          title = Text(name: "reminder_notif_check", arguments: [.text(plant.name)])
        } else if job.type == ReminderPresets.fertilize {
          title = Text(name: "reminder_notif_fertilize", arguments: [.text(plant.name)])
        } else {
          title = Text(name: "reminder_notif_generic", arguments: [.text(display), .text(plant.name)])
        }
        let note = item?.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        events.append(
          Event(
            id: reminderPrefix + plant.id.uuidString + "." + job.id + "." + String(seconds),
            type: typeReminder, title: title,
            body: .plain(note.isEmpty ? display : note),
            deeplink: "plant:" + plant.id.uuidString, createdAt: seconds))
      }
    }
    return events.sorted { $0.createdAt < $1.createdAt }
  }

  /// Where a row leads (`NotificationRouter`). Nil: Home. A decision has no page of its
  /// own: its row opens in place in the notification centre.
  enum Target: Equatable {
    case post(String, answer: String?)
    case decision(String)
    case plant(UUID)
  }

  static func target(_ deeplink: String?) -> Target? {
    guard let deeplink, let colon = deeplink.firstIndex(of: ":") else { return nil }
    let prefix = String(deeplink[..<colon])
    let rest = String(deeplink[deeplink.index(after: colon)...])
    switch prefix {
    case linkPost:
      let parts = rest.split(separator: ":", maxSplits: 1).map(String.init)
      guard let post = parts.first, !post.isEmpty else { return nil }
      return .post(post, answer: parts.count > 1 ? parts[1] : nil)
    case linkDecision:
      return rest.isEmpty ? nil : .decision(rest)
    case "plant":
      return UUID(uuidString: rest).map(Target.plant)
    default:
      return nil
    }
  }
}
