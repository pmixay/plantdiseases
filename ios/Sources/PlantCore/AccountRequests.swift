import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Requests to the account service (`account-server/openapi.json`, base `API.account`).
/// Secrets travel only in JSON bodies or the Authorization header, never in a URL.
enum AccountAPI {
  static func post(_ path: String, _ body: [String: Any], method: String? = nil, bearer: String? = nil)
    -> URLRequest
  {
    let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    var request = API.request(path, body: data, method: method, root: API.account)
    if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
    return request
  }

  static func get(_ path: String, bearer: String, method: String = "GET") -> URLRequest {
    var request = API.request(path, method: method, root: API.account)
    request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
    return request
  }

  // Sign-in

  static func login(email: String, password: String, installation: String) -> URLRequest {
    post(
      "auth/email/login",
      ["email": email.trimmingCharacters(in: .whitespaces), "password": password, "installation_id": installation])
  }

  static func register(email: String, password: String, installation: String) -> URLRequest {
    post(
      "auth/email/register",
      ["email": email.trimmingCharacters(in: .whitespaces), "password": password, "installation_id": installation])
  }

  static func verify(pending: String, code: String, installation: String) -> URLRequest {
    post(
      "auth/email/verify",
      [
        "pending_signup_token": pending, "code": code.trimmingCharacters(in: .whitespaces),
        "installation_id": installation,
      ])
  }

  /// Asks for a reset token, so nobody else's guesses or requests can void the mailed code.
  static func resetRequest(email: String) -> URLRequest {
    post(
      "auth/email/password-reset/request",
      ["email": email.trimmingCharacters(in: .whitespaces), "with_token": true])
  }

  static func resetConfirm(email: String, code: String, newPassword: String, token: String?)
    -> URLRequest
  {
    var body: [String: Any] = [
      "email": email.trimmingCharacters(in: .whitespaces),
      "code": code.trimmingCharacters(in: .whitespaces), "new_password": newPassword,
    ]
    if let token { body["reset_token"] = token }
    return post("auth/email/password-reset/confirm", body)
  }

  static func yandexExchange(providerToken: String, installation: String) -> URLRequest {
    post(
      "auth/yandex/exchange",
      ["provider_access_token": providerToken, "installation_id": installation])
  }

  // Two-phase signup

  static func completeSignup(_ op: SignupOperation, nickname: String) -> URLRequest {
    post(
      "auth/signup/complete",
      [
        "pending_signup_token": op.pendingToken, "completion_id": op.completionID,
        "nickname": nickname, "installation_id": op.installationID,
      ])
  }

  static func confirmSignup(_ op: SignupOperation) -> URLRequest {
    post(
      "auth/signup/confirm",
      [
        "pending_signup_token": op.pendingToken, "completion_id": op.completionID,
        "installation_id": op.installationID,
      ])
  }

  static func cancelSignup(_ op: SignupOperation) -> URLRequest {
    post(
      "auth/signup/cancel",
      [
        "pending_signup_token": op.pendingToken, "completion_id": op.completionID,
        "installation_id": op.installationID,
      ])
  }

  // Session

  static func refresh(_ token: String, rotation: String) -> URLRequest {
    post("auth/refresh", ["refresh_token": token, "rotation_id": rotation])
  }

  static func logout(_ refreshToken: String) -> URLRequest {
    var request = post("auth/logout", ["refresh_token": refreshToken])
    request.timeoutInterval = 8
    return request
  }

  // Member

  static func me(_ token: String) -> URLRequest { get("me", bearer: token) }
  static func sessions(_ token: String) -> URLRequest { get("auth/sessions", bearer: token) }
  static func entitlements(_ token: String) -> URLRequest { get("entitlements", bearer: token) }

  static func revokeSession(_ id: String, token: String) -> URLRequest {
    get("auth/sessions/" + id, bearer: token, method: "DELETE")
  }

  static func nickname(_ nickname: String, token: String) -> URLRequest {
    post("me/nickname", ["nickname": nickname], method: "PATCH", bearer: token)
  }

  static func emailReauth(password: String, token: String) -> URLRequest {
    post("auth/email/reauth", ["password": password, "scope": "deletion"], bearer: token)
  }

  static func providerReauth(provider: String, providerToken: String, token: String) -> URLRequest {
    post(
      "auth/reauth",
      ["provider": provider, "provider_access_token": providerToken, "scope": "deletion"],
      bearer: token)
  }

  static func deleteAccount(reauth: String, token: String) -> URLRequest {
    post("me", ["reauth_token": reauth], method: "DELETE", bearer: token)
  }
}

/// App API requests of the profile (base `API.root`). `API.send` adds the member's token.
enum CommunityProfileAPI {
  static func me() -> URLRequest { API.request("community/me/achievements") }

  static func avatarURL(author: String, version: Int64?) -> URL? {
    guard author.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
      !author.isEmpty
    else { return nil }
    var parts = URLComponents(
      url: API.root.appendingPathComponent("community/avatars/" + author),
      resolvingAgainstBaseURL: false)
    if let version { parts?.queryItems = [URLQueryItem(name: "v", value: String(version))] }
    return parts?.url
  }

  /// A JPEG the caller has already re-encoded (no metadata), as the multipart field `image`.
  static func uploadAvatar(_ jpeg: Data) -> URLRequest {
    let boundary = UUID().uuidString
    var body = Data(
      "--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"avatar.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
        .utf8)
    body.append(jpeg)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    return API.request(
      "community/me/avatar", body: body, type: "multipart/form-data; boundary=\(boundary)",
      method: "PUT")
  }

  static func deleteAvatar() -> URLRequest { API.request("community/me/avatar", method: "DELETE") }
}
