import Foundation

/// The text rules of Android's journal editor (JournalEditor.showJournalEditor), the sheet of
/// every journal action of the plant screen: at most 1024 characters, trimmed on Save, and a
/// note may not be saved empty while the other entries (watering, feeding, pruning,
/// repotting, misting, a photo caption) may.
enum JournalEntryText {
  /// TEXT_FIELD_MAX_LENGTH.
  static let limit = 1024

  /// The typed text, cut at the limit.
  static func clipped(_ text: String) -> String {
    text.count > limit ? String(text.prefix(limit)) : text
  }

  /// What Save stores: the trimmed text, or nil when the entry needs text and has none (the
  /// sheet then stays open with Android's "text required" error).
  static func saved(_ text: String, needsText: Bool) -> String? {
    let clean = clipped(text).trimmingCharacters(in: .whitespacesAndNewlines)
    return needsText && clean.isEmpty ? nil : clean
  }
}
