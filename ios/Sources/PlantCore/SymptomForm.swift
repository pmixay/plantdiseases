import Foundation

/// The answers of the symptom checker (`SymptomCheckerActivity`): one option per question,
/// a second tap on the chosen option clears it, and the answers go to the server once at
/// least two questions are answered and the phone is online.
struct SymptomForm: Equatable {
  static let minimumAnswers = 2

  private(set) var answers = [String: String]()

  /// Picks `option` for `question`, or clears the question when that option was chosen.
  mutating func toggle(_ question: String, _ option: String) {
    if answers[question] == option {
      answers[question] = nil
    } else {
      answers[question] = option
    }
  }

  func isChosen(_ question: String, _ option: String) -> Bool { answers[question] == option }

  var enough: Bool { answers.count >= Self.minimumAnswers }

  /// The submit button: enough answers, online, and no request already running.
  func canSubmit(online: Bool, busy: Bool) -> Bool { enough && online && !busy }

  mutating func reset() { answers.removeAll() }
}
