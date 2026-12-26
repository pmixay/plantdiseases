import AuthenticationServices
import UIKit

/// Yandex ID in the system web sheet. The sheet waits for the redirect of Yandex's Android
/// library (see `YandexOAuth`), so the app needs no registration of its own with Yandex.
@MainActor
final class YandexWebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
  private var session: ASWebAuthenticationSession?

  /// A Yandex access token for the account service's exchange.
  static func token() async throws -> String {
    let attempt = YandexOAuth.Attempt()
    let flow = YandexWebSignIn()
    return try attempt.token(from: try await flow.authorize(attempt.authorizeURL))
  }

  private func authorize(_ url: URL) async throws -> URL {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
      let web = ASWebAuthenticationSession(
        url: url, callbackURLScheme: YandexOAuth.callbackScheme
      ) { callback, error in
        if let callback {
          continuation.resume(returning: callback)
        } else if let error = error as? ASWebAuthenticationSessionError,
          error.code == .canceledLogin
        {
          continuation.resume(throwing: AccountError.cancelled)
        } else {
          continuation.resume(throwing: AccountError.network)
        }
      }
      web.presentationContextProvider = self
      // Like the browser tab on Android: a Yandex session already open in Safari is offered.
      web.prefersEphemeralWebBrowserSession = false
      session = web
      if !web.start() { continuation.resume(throwing: AccountError.server(503, "provider_unavailable")) }
    }
  }

  nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    MainActor.assumeIsolated {
      let windows = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
      return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
    }
  }
}
