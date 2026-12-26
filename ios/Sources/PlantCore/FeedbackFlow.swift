import Foundation

/// POST /api/feedback and /api/feedback/image answer.
struct FeedbackReply: Decodable, Equatable {
  var updated: Bool?
  var stored_image: Bool?
}

/// "Was this right?": the labels a correction can pick, the reasons, and what a refusal of the
/// server means for the card.
enum FeedbackFlow {
  /// The classes of the head in Android's order, then the labels only feedback accepts.
  static let choices = [
    "healthy", "powdery_mildew", "gray_mold_botrytis", "leaf_spot", "viral_disease", "pests",
    "not_a_plant", "edema", "sunburn_or_scorch", "leaf_scorch_underwatering",
    "nutrient_deficiency", "other",
  ]
  static let outOfHead = ["edema", "sunburn_or_scorch", "other", "is_a_plant"]

  /// The labels offered for a correction: not the one the model gave, not the rejection head.
  static func choices(excluding key: String?) -> [String] {
    choices.filter { $0 != key && $0 != "not_a_plant" }
  }

  static let reasons: [(key: String, text: ScanText)] = [
    ("wrong_class", ScanText("The diagnosis is wrong", "Диагноз неверный")),
    ("low_quality_image", ScanText("The photo is poor", "Плохое фото")),
    ("occluded", ScanText("The leaf is partly covered", "Лист частично закрыт")),
    ("multiple_plants", ScanText("Several plants in the photo", "На фото несколько растений")),
    ("ambiguous_symptoms", ScanText("The symptoms are unclear", "Симптомы неясны")),
    ("other", ScanText("Another reason", "Другая причина")),
  ]

  static let title = ScanText("Was this right?", "Это верно?")
  static let rejectionTitle = ScanText("Is this a plant?", "Это растение?")
  static let yes = ScanText("Yes", "Да")
  static let no = ScanText("No", "Нет")
  static let isAPlant = ScanText("This is a plant", "Это растение")
  static let thanks = ScanText("Thank you for the answer.", "Спасибо за ответ.")
  static let thanksPhoto = ScanText(
    "Thank you. The leaf photo helps to improve the model.",
    "Спасибо. Фото листа поможет улучшить модель.")
  static let correctionTitle = ScanText("What is it?", "Что это?")
  static let correctionDisclosure = ScanText(
    "Sending this correction uploads the cropped leaf photo to the PlantDiseases server for retraining. No account or device data goes with it.",
    "Отправка исправления загрузит обрезанное фото листа на сервер PlantDiseases для дообучения. Данные аккаунта и устройства не передаются.")
  static let send = ScanText("Send", "Отправить")
  static let expired = ScanText(
    "This answer can no longer be sent.", "Этот ответ уже нельзя отправить.")

  /// The label the receipt of a "no" carries. Rejections send `is_a_plant`.
  static func correctedClass(_ choice: String?) -> String? { choice }

  /// What a server refusal means for the card. A used or expired receipt ends the card.
  enum Outcome: Equatable { case retry, finished, unavailable }
  static func outcome(_ error: Error) -> Outcome {
    guard let api = error as? APIError else { return .retry }
    switch api {
    case .server(let status, let code):
      if [409, 422].contains(status) { return .finished }
      if status == 503, code == "privacy_screen_unavailable" { return .unavailable }
      return .retry
    case .quota: return .unavailable
    default: return .retry
    }
  }

  /// The server would not take the photo of a correction: it found no leaf crop it may keep,
  /// or its privacy screen is down. It refuses before it uses the receipt, so the label can
  /// still be sent without the photo.
  static func photoRefused(_ error: Error) -> Bool {
    guard case APIError.server(let status, let code) = error else { return false }
    return (status == 422 && code == "unsafe_training_image")
      || (status == 503 && code == "privacy_screen_unavailable")
  }

  static let storageKey = "feedbackSent."

  /// The Android string that names a correction class (`feedback_class_<key>`).
  static func classLabel(_ key: String) -> String { "feedback_class_" + key }
  /// The Android string that names a reason (`feedback_reason_<key>`).
  static func reasonLabel(_ key: String) -> String { "feedback_reason_" + key }
}
