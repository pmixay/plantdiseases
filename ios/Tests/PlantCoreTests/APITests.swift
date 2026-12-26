import XCTest

@testable import PlantCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class APITests: XCTestCase {
  private func refusal(_ status: Int, _ body: String, throttled: Bool = false) -> APIError {
    APIError(status: status, body: Data(body.utf8), throttled: throttled)
  }

  func testRefusalsMapToTheErrorsScreensReactTo() {
    guard case .signInRequired = refusal(401, #"{"detail":"not_authenticated"}"#) else {
      return XCTFail("401 asks for an account")
    }
    // A used-up daily allowance, as the app API words it.
    guard case .quota = refusal(429, #"{"detail":"quota_exhausted"}"#) else {
      return XCTFail("a used-up allowance is a quota")
    }
    // Too many requests in a short time: the same status, with Retry-After.
    let throttled = refusal(
      429, #"{"detail":"Too many requests. Please wait before trying again."}"#, throttled: true)
    guard case .server(429, "rate_limited") = throttled else {
      return XCTFail("a rate limit is not a quota")
    }
    XCTAssertEqual(refusal(402, #"{"detail":"pro_required"}"#).code, "pro_required")
    // The account service nests its code.
    XCTAssertEqual(
      refusal(409, #"{"error":{"code":"nickname_taken","message":"x"}}"#).code, "nickname_taken")
    XCTAssertNil(refusal(500, "oops").code)
  }

  func testTheMemberTokenGoesOnlyToTheAppAPI() {
    XCTAssertTrue(API.scoped(API.request("community/posts")))
    XCTAssertFalse(API.scoped(API.request("me", root: API.account)))
    XCTAssertFalse(API.scoped(URLRequest(url: URL(string: "https://example.org/api/x")!)))
  }
}
