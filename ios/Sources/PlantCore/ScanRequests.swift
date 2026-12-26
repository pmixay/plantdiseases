import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The requests of the scan, result, species, doctor and symptom screens, built with
/// `API.request` so they carry the member's token like every other app API call.
enum ScanRequests {
  /// A multipart body with one JPEG part named `image` and optional text fields before it.
  static func multipart(
    image: Data, fields: [(String, String)] = [], boundary: String = UUID().uuidString
  ) -> (body: Data, type: String) {
    var body = Data()
    for (name, value) in fields {
      body.append(
        Data(
          "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
            .utf8))
    }
    body.append(
      Data(
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"leaf.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
          .utf8))
    body.append(image)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    return (body, "multipart/form-data; boundary=\(boundary)")
  }

  /// POST /api/identify. Android sends `organ=auto` and the UI locale.
  static func identify(_ image: Data, locale: String) -> URLRequest {
    let part = multipart(image: image)
    return API.request(
      "identify", query: ["locale": locale, "organ": "auto"], body: part.body, type: part.type)
  }

  /// POST /api/care-plan. `purpose` is `scan` (metered AI summary), `species` (a species'
  /// general care, never metered) or `checklist`.
  static func carePlan(
    disease: String, species: String?, locale: String, purpose: String = "scan",
    season: String? = nil
  ) throws -> URLRequest {
    var body: [String: Any] = [
      "disease": disease, "light": "bright_indirect", "locale": locale, "purpose": purpose,
    ]
    if let species = species?.trimmingCharacters(in: .whitespacesAndNewlines), !species.isEmpty {
      body["species"] = String(species.prefix(128))
    }
    if let season { body["season"] = season }
    return try API.json("care-plan", body)
  }

  /// POST /api/chat. The server keeps the history of `session`; the app sends one turn.
  static func chat(
    session: String, message: String, locale: String, diagnosis: [String: Any]?
  ) throws -> URLRequest {
    var body: [String: Any] = ["session_id": session, "message": message, "locale": locale]
    if let diagnosis, !diagnosis.isEmpty { body["diagnosis"] = diagnosis }
    return try API.json("chat", body)
  }

  /// POST /api/feedback with the one-use receipt of the response.
  static func feedback(receipt: String, correct: Bool, correctedClass: String?, reason: String?)
    throws -> URLRequest
  {
    var body: [String: Any] = ["feedback_receipt": receipt, "correct": correct]
    if let correctedClass { body["corrected_class"] = correctedClass }
    if let reason { body["reason"] = reason }
    return try API.json("feedback", body)
  }

  /// POST /api/feedback/image: a correction together with the photo, in one request because
  /// the receipt is one-use.
  static func feedbackImage(
    receipt: String, correct: Bool, correctedClass: String?, reason: String?, image: Data
  ) -> URLRequest {
    var fields = [("feedback_receipt", receipt), ("correct", correct ? "true" : "false")]
    if let correctedClass { fields.append(("corrected_class", correctedClass)) }
    if let reason { fields.append(("reason", reason)) }
    let part = multipart(image: image, fields: fields)
    return API.request("feedback/image", body: part.body, type: part.type)
  }

  /// POST /api/symptom-diagnose.
  static func symptoms(answers: [String: String], locale: String) throws -> URLRequest {
    try API.json("symptom-diagnose", ["answers": answers, "locale": locale])
  }

  /// GET /api/species-info.
  static func speciesInfo(_ name: String, locale: String) -> URLRequest {
    API.request("species-info", query: ["name": name, "locale": locale])
  }

  /// GET /api/species-profile. `profile_version` only busts intermediary caches.
  static func speciesProfile(_ name: String, common: String?, locale: String) -> URLRequest {
    var query = ["name": name, "locale": locale, "profile_version": "4"]
    if let common, !common.isEmpty { query["common"] = common }
    return API.request("species-profile", query: query)
  }

  /// GET /api/species-diseases.
  static func speciesDiseases(_ name: String, common: String?, locale: String) -> URLRequest {
    var query = ["name": name, "locale": locale]
    if let common, !common.isEmpty { query["common"] = common }
    return API.request("species-diseases", query: query)
  }

  /// GET /api/community/by-species: shared scans of one species, nearest first only when a
  /// location is sent, which this app does not do.
  static func communityBySpecies(_ name: String, limit: Int = 12) -> URLRequest {
    API.request("community/by-species", query: ["species": name, "limit": String(limit)])
  }

  /// The address of a server-relative photo path such as `api/plant-photo?u=...` or
  /// `api/community/thumb/<file>`. An absolute address stays as it is.
  static func photoURL(_ raw: String?) -> URL? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    if raw.lowercased().hasPrefix("http") { return URL(string: raw) }
    let host = API.root.deletingLastPathComponent().absoluteString
    return URL(string: host + raw)
  }
}
