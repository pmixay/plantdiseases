import Foundation

/// The two documents Android's PrivacyPolicyActivity shows as native text: the privacy
/// policy (`assets/privacy_policy.html`) and the community rules
/// (`assets/community_rules.html`). Both are read with `RulesParser`, the port of
/// `PrivacyPolicyParser`.
enum LegalDocument: Equatable {
  case privacy, rules

  /// The file name in the app bundle, without the extension.
  var resource: String {
    switch self {
    case .privacy: return "privacy_policy"
    case .rules: return "community_rules"
    }
  }

  /// Only mail and web links leave the page (`ALLOWED_LINK_SCHEMES`); others are plain text.
  static func opens(_ url: URL?) -> Bool {
    guard let scheme = url?.scheme?.lowercased() else { return false }
    return ["mailto", "https", "http"].contains(scheme)
  }
}
