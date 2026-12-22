import Foundation

/// POST /api/chat answer. A refusal arrives as 200 with `available: false` and a `reason`.
struct DoctorReply: Decodable, Equatable {
  var available: Bool?
  var reply: String?
  var fallback: String?
  var reason: String?
}

/// The state of the plant doctor chat: the messages, the session id the server keys its
/// history by, and the diagnosis context sent with each question.
struct DoctorChat: Equatable {
  struct Message: Equatable, Identifiable {
    enum Role: Equatable { case user, doctor, notice }
    let id: Int
    let role: Role
    let text: String
  }

  static let maxMessage = 2000
  private(set) var messages = [Message]()
  private var counter = 0
  /// The server keeps history per session id for an hour and caps the turns; a new id starts
  /// a fresh conversation.
  private(set) var session: String

  init(scan: UUID, epoch: Int = 0) {
    session = Self.sessionID(scan: scan, epoch: epoch)
  }

  static func sessionID(scan: UUID, epoch: Int) -> String {
    String(("\(scan.uuidString.lowercased())-\(epoch)").prefix(64))
  }

  /// The question as sent: trimmed, nil when empty or too long to send.
  static func prepared(_ text: String) -> String? {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.isEmpty || clean.count > maxMessage ? nil : clean
  }

  mutating func ask(_ text: String) {
    counter += 1
    messages.append(Message(id: counter, role: .user, text: text))
  }

  /// Adds the doctor's answer, or the server's fallback text and a notice with the reason.
  mutating func receive(_ reply: DoctorReply, russian: Bool) {
    counter += 1
    if reply.available != false, let text = reply.reply, !text.isEmpty {
      messages.append(Message(id: counter, role: .doctor, text: text))
      return
    }
    if let fallback = reply.fallback, !fallback.isEmpty {
      messages.append(Message(id: counter, role: .doctor, text: fallback))
      counter += 1
    }
    messages.append(
      Message(id: counter, role: .notice, text: Self.unavailable(reply.reason, russian)))
  }

  mutating func fail(_ text: String) {
    counter += 1
    messages.append(Message(id: counter, role: .notice, text: text))
  }

  /// A new conversation: the old history on the server is left behind.
  mutating func restart(scan: UUID, epoch: Int) {
    self = DoctorChat(scan: scan, epoch: epoch)
  }

  static func unavailable(_ reason: String?, _ russian: Bool) -> String {
    switch reason {
    case "daily_quota":
      return russian
        ? "Дневной лимит вопросов врачу растений исчерпан. Попробуйте завтра."
        : "The daily limit of plant doctor questions is used up. Try again tomorrow."
    case "session_turn_cap", "session_token_cap":
      return russian
        ? "Этот разговор стал слишком длинным. Начните новый." : "This conversation got too long. Start a new one."
    case "message_too_long":
      return russian ? "Вопрос слишком длинный." : "The question is too long."
    case "empty_message":
      return russian ? "Введите вопрос." : "Type a question."
    default:
      return russian
        ? "ИИ-врач сейчас недоступен. Попробуйте позже." : "The AI plant doctor is unavailable right now. Try again later."
    }
  }

  /// The hints that rotate in the empty chat.
  static let hints = [
    ScanText("Ask about this diagnosis", "Спросите о диагнозе"),
    ScanText("How often should I water it?", "Как часто его поливать?"),
    ScanText("Can I save this plant?", "Можно ли спасти растение?"),
    ScanText("What should I do first?", "Что сделать в первую очередь?"),
  ]
  static let hintSeconds = 3.5
  static func hint(at tick: Int) -> ScanText { hints[((tick % hints.count) + hints.count) % hints.count] }

  static let disclosure = ScanText(
    "Your question and the diagnosis are sent to an AI service. Answers are advice, not a verdict.",
    "Вопрос и диагноз отправляются ИИ-сервису. Ответы носят справочный характер.")

  /// What the server may know of the diagnosis. A rejected scan sends only what the plant is.
  static func context(_ d: Diagnosis, russian: Bool) -> [String: Any] {
    var info = [String: Any]()
    let species = d.species?.best?.scientific_name
    if let species, !species.isEmpty { info["species"] = species }
    if let common = d.species?.best?.common_name, !common.isEmpty { info["plant_name"] = common }
    if d.reason != nil { return info }
    if let key = d.class_name { info["class_name"] = key }
    info["disease_name"] = d.title(russian)
    if let confidence = d.confidence { info["confidence"] = Double(confidence) }
    if let severity = d.severity { info["severity"] = severity }
    info["is_healthy"] = d.isHealthyVerdict
    if let warnings = d.warnings, !warnings.isEmpty { info["warnings"] = warnings }
    return info
  }
}
