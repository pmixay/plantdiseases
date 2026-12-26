import Foundation

/// One user-visible string in both languages. The screens pick with `text(s.russian)`.
struct ScanText: Equatable {
  let en: String
  let ru: String
  init(_ en: String, _ ru: String) {
    self.en = en
    self.ru = ru
  }
  func callAsFunction(_ russian: Bool) -> String { russian ? ru : en }
  /// Puts `value` where the text has `{}`, in both languages.
  func filling(_ value: String) -> ScanText {
    ScanText(
      en.replacingOccurrences(of: "{}", with: value),
      ru.replacingOccurrences(of: "{}", with: value))
  }
}
