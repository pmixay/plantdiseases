import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct LeafBatch: Decodable {
  struct Frontier: Decodable { var status: String? }
  let available: Bool
  var results: [Diagnosis]?
  var frontier: Frontier?
}

extension LeafBatch {
  private enum CodingKeys: String, CodingKey { case available, results, frontier }
  private struct Item: Decodable {
    let value: Diagnosis
    init(from decoder: Decoder) throws {
      value = (try? Diagnosis(from: decoder)) ?? Diagnosis(available: false)
    }
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    available = try fields.decode(Bool.self, forKey: .available)
    results = try fields.decodeIfPresent([Item].self, forKey: .results)?.map(\.value)
    frontier = try? fields.decode(Frontier.self, forKey: .frontier)
  }
}

extension Diagnosis.Detection {
  func matchesLeaf(_ target: LiveBox) -> Bool {
    guard target.valid, let w = image_width, let h = image_height,
      (1...1024).contains(w), (1...1024).contains(h) else { return false }
    let close = target.width * target.height >= 0.6
    let list = regions ?? []
    guard let r = primary_region else { return close && list.isEmpty }
    guard list.contains(where: {
      $0.x == r.x && $0.y == r.y && $0.width == r.width && $0.height == r.height
    }), r.x >= 0, r.y >= 0, r.width > 0, r.height > 0,
      r.x <= w - r.width, r.y <= h - r.height else { return false }
    let region = LiveBox(left: Float(r.x) / Float(w), top: Float(r.y) / Float(h),
                         right: Float(r.x + r.width) / Float(w), bottom: Float(r.y + r.height) / Float(h), score: 1)
    if !close { return list.count == 1 && region.iou(target) >= 0.5 }
    let dx = max(0, min(target.right, region.right) - max(target.left, region.left))
    let dy = max(0, min(target.bottom, region.bottom) - max(target.top, region.top))
    return dx * dy >= 0.5 * region.width * region.height
  }
}

struct LeafAnswer: Identifiable {
  let photo: LeafPhoto
  let response: Diagnosis?
  let answer: Diagnosis?
  let certain: Bool
  var id: Int { photo.id }
  var healthy: Bool { answer?.class_name == "healthy" }
  var confidence: Float { answer?.confidence ?? 0 }

  init(_ photo: LeafPhoto, _ response: Diagnosis?) {
    self.photo = photo
    self.response = response
    // The production analysis payload omits available on success.
    guard let d = response, d.available != false, d.family == "gamma" || d.family == "frontier",
      d.requested_family == d.family, d.family_fallback_reason == nil, d.verdict_status == "accepted",
      d.reason == nil, (try? d.validated()) != nil, d.is_healthy == (d.class_name == "healthy"),
      d.detection?.matchesLeaf(photo.target) == true else {
      answer = nil
      certain = false
      return
    }
    answer = d
    certain = (d.confidence ?? 0) >= 0.75 && d.warnings?.isEmpty != false
      && (d.prediction_set == nil || d.prediction_set?.classes == [d.class_name ?? ""])
      && d.detection?.is_diseased == (d.class_name != "healthy")
  }
}

struct LeafSummary {
  struct Finding: Identifiable {
    let id: String
    let count: Int
    let mean: Double
    let best: LeafAnswer
  }
  let checked, healthy, unresolved: Int
  let diseases: [Finding]
  let main: LeafAnswer?
  var share: Int { main?.healthy == true ? healthy : diseases.first?.count ?? 0 }

  init(_ rows: [LeafAnswer]) {
    func strongest(_ group: [LeafAnswer]) -> LeafAnswer? {
      group.max { a, b in a.certain == b.certain ? a.confidence < b.confidence : b.certain }
    }
    checked = rows.count
    unresolved = rows.filter { $0.answer == nil }.count
    let good = rows.filter(\.healthy)
    healthy = good.count
    var findings = [Finding]()
    for row in rows where !row.healthy {
      guard let key = row.answer?.class_name, !findings.contains(where: { $0.id == key }) else { continue }
      let group = rows.filter { $0.answer?.class_name == key }
      guard let best = strongest(group) else { continue }
      let mean = group.reduce(0.0) { $0 + Double($1.confidence) } / Double(group.count)
      findings.append(Finding(id: key, count: group.count, mean: mean, best: best))
    }
    diseases = findings.sorted { a, b in
      if a.best.certain != b.best.certain { return a.best.certain }
      if a.count != b.count { return a.count > b.count }
      return a.mean > b.mean
    }
    let mostly = healthy > 0 && healthy * 2 >= checked
      && (good.contains(where: \.certain) || healthy > checked - unresolved - healthy)
    if let first = diseases.first, first.best.certain || !mostly { main = first.best }
    else { main = mostly ? strongest(good) : nil }
  }
}

struct LeafMetrics: Codable {
  struct Local: Codable {
    let id, views: Int
    let rank: LeafEvidence.Rank
    let probabilities: [String: Float]
    var confirmed: String?
    var frontier = false
  }
  var version = ""
  var backend = ""
  var classifier = ""
  var detectorPlan, aquaPlan: LiveBackend?
  var warmMS = 0.0
  var thermalStart = 0, thermalEnd = 0
  var frames = 0, tiles = 0, crops = 0, small = 0, classified = 0, stills = 0, tracks = 0, directions = 0, goal = 0
  var elapsedMS = 0.0, prepareMS = 0.0, detectorMS = 0.0, decodeMS = 0.0, aquaMS = 0.0
  var local = [Local]()
  var frontierStatus: String?
  /// `LiveRelease.trackTemperature` as applied. Missing in older scans, which used 1.
  var track_temperature: Double? = 1
  /// As exported: the report always names the temperature.
  var report: LeafMetrics {
    var copy = self
    copy.track_temperature = track_temperature ?? 1
    return copy
  }
  var fps: Double { elapsedMS > 0 ? Double(frames) * 1000 / elapsedMS : 0 }
}

struct LeafRecord: Identifiable, Codable {
  let id: UUID
  let date: Date
  let photos: [LeafPhoto]
  let overview: Data?
  let outlines: [LiveBox]
  let results: [Diagnosis]
  var species: String?
  var common: String?
  var metrics: LeafMetrics
  /// The garden plant. `LeafArchive` keeps it on the card.
  var plant: UUID?
  var rows: [LeafAnswer] { zip(photos, results).map { LeafAnswer($0.0, $0.1) } }
  var summary: LeafSummary { LeafSummary(rows) }
}

/// Freeze both the bytes and their targets. The id is the server's key for the pass: a repeated
/// request gets the same answers and is not charged again.
final class LeafSubmission: Identifiable {
  let id = UUID()
  let photos: [LeafPhoto]
  let overview: Data?
  let outlines: [LiveBox]
  let metrics: LeafMetrics
  /// The plant whose page started the scan.
  var plant: UUID?
  private var sent = false
  private var consumed = false
  private var answered = false
  private var identified = false

  init(photos: [LeafPhoto], overview: Data?, outlines: [LiveBox], metrics: LeafMetrics) {
    self.photos = photos.filter(\.sendable)
    self.overview = overview
    self.outlines = outlines
    self.metrics = metrics
  }

  func confirm() throws -> URLRequest {
    guard !consumed, (1...8).contains(photos.count),
      Set(photos.map(\.id)).count == photos.count else { throw APIError.invalid }
    sent = true
    let boundary = UUID().uuidString
    var data = Data()
    for (index, photo) in photos.enumerated() {
      data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"frames\"; filename=\"leaf\(index).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
      data.append(photo.jpeg)
      data.append(Data("\r\n".utf8))
    }
    data.append(Data("--\(boundary)--\r\n".utf8))
    var request = API.request("live/confirm", body: data, type: "multipart/form-data; boundary=\(boundary)")
    request.setValue(id.uuidString, forHTTPHeaderField: "X-Idempotency-Key")
    request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
    // Longer than the server's silence: it sends a line every eight seconds.
    request.timeoutInterval = 60
    return request
  }

  func merge(_ batch: LeafBatch) throws -> LeafRecord {
    guard sent, !consumed else { throw APIError.invalid }
    consumed = true
    guard batch.available, let results = batch.results, results.count == photos.count,
      results.contains(where: { (try? $0.validated()) != nil }) else { throw APIError.invalid }
    answered = true
    var report = metrics
    report.frontierStatus = batch.frontier?.status
    for (photo, result) in zip(photos, results) {
      if let i = report.local.firstIndex(where: { $0.id == photo.id }) {
        let row = LeafAnswer(photo, result)
        report.local[i].confirmed = row.certain ? result.class_name : nil
        report.local[i].frontier = result.family == "frontier"
      }
    }
    return LeafRecord(id: id, date: Date(), photos: photos, overview: overview,
                      outlines: outlines, results: results, metrics: report, plant: plant)
  }

  func identify(locale: String) -> URLRequest? {
    guard sent, answered, !identified, let overview, LeafPhoto.accepted(overview) else { return nil }
    identified = true
    let part = ScanRequests.multipart(image: overview)
    var request = API.request("live/identify", query: ["locale": locale, "organ": "auto"],
                              body: part.body, type: part.type)
    request.setValue(id.uuidString, forHTTPHeaderField: "X-Idempotency-Key")
    return request
  }
}
