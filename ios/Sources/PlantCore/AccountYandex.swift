import Foundation

/// Yandex ID sign-in in a web sheet, on the registration the Android app already has.
///
/// The Android app signs in through Yandex's library (`com.yandex.android:authsdk`), which
/// asks `oauth.yandex.ru/authorize` for a token (`response_type=token`) and takes the answer
/// on one of two redirects: an app link, or the custom scheme `yx<client id>`. The custom
/// scheme needs nothing registered for iPhone, and a web sign-in session can wait for it,
/// so this builds the same request with that redirect. The token is the kind the Android
/// app sends to `auth/yandex/exchange`.
enum YandexOAuth {
  /// The public client id of the Android app (`yandexClientId` in
  /// `android/app/build.gradle.kts`). The account service accepts only tokens of this client.
  static let clientID = "2b439944bb4c4e33b85e20290aca6c7f"
  static let callbackScheme = "yx" + clientID
  /// The custom-scheme redirect of Yandex's Android library, as that library spells it.
  static let redirectURI = callbackScheme + ":///auth/finish?platform=android"
  static let authorizeURL = URL(string: "https://oauth.yandex.ru/authorize")!

  /// One sign-in attempt: the state that ties the answer to the request.
  struct Attempt: Equatable {
    let state: String

    init(state: String) {
      self.state = state
    }

    /// A fresh random state of 22 characters (16 random bytes).
    init() {
      var generator = SystemRandomNumberGenerator()
      state = YandexOAuth.base64URL((0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    var authorizeURL: URL {
      var parts = URLComponents(url: YandexOAuth.authorizeURL, resolvingAgainstBaseURL: false)!
      parts.queryItems = [
        URLQueryItem(name: "response_type", value: "token"),
        URLQueryItem(name: "client_id", value: YandexOAuth.clientID),
        URLQueryItem(name: "redirect_uri", value: YandexOAuth.redirectURI),
        URLQueryItem(name: "state", value: state),
        URLQueryItem(name: "force_confirm", value: "true"),
      ]
      return parts.url!
    }

    /// The Yandex token of a redirect, after checking that it answers this attempt. Yandex
    /// puts the answer in the fragment; a refusal may come in the query.
    func token(from callback: URL) throws -> String {
      guard callback.scheme == YandexOAuth.callbackScheme,
        let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
      else { throw AccountError.invalid }
      var answer = [String: String]()
      for item in parts.queryItems ?? [] { answer[item.name] = item.value ?? "" }
      for pair in (parts.percentEncodedFragment ?? "").split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { answer[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
      }
      guard answer["state"] == state else { throw AccountError.invalid }
      if answer["error"] == "access_denied" { throw AccountError.cancelled }
      if answer["error"] != nil { throw AccountError.server(400, "provider_unavailable") }
      guard let token = answer["access_token"], !token.isEmpty else { throw AccountError.invalid }
      return token
    }
  }

  static func base64URL(_ bytes: [UInt8]) -> String {
    Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
