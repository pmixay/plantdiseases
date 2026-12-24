import Foundation
import XCTest

@testable import PlantCore

/// The box of a leaf in its photo, and the server's answers about it.
let resultBox = Box(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9)

func liveAnswer(_ key: String, _ score: Float = 0.85, family: String = "gamma") -> Diagnosis {
  let region = Diagnosis.Detection.Region(x: 80, y: 60, width: 640, height: 480)
  let other = key == "healthy" ? "pests" : "healthy"
  var answer = Diagnosis()
  answer.available = true
  answer.requested_family = family
  answer.family = family
  answer.verdict_status = "accepted"
  answer.class_name = key
  answer.disease_name = key
  answer.confidence = score
  answer.is_healthy = key == "healthy"
  answer.all_probs = Dictionary(
    uniqueKeysWithValues: Diagnosis.labels.map {
      ($0, $0 == key ? score : $0 == other ? 1 - score : 0)
    })
  answer.top_k = [Diagnosis.Candidate(class: key, confidence: score)]
  answer.detection = Diagnosis.Detection(
    is_diseased: key != "healthy", image_width: 800, image_height: 600, regions: [region],
    primary_region: region)
  return answer
}

/// The server could not judge the photo.
let blurryAnswer: Diagnosis = {
  var answer = Diagnosis()
  answer.warnings = ["blurry_image"]
  answer.abstained = true
  answer.abstention_reason = "image_quality"
  answer.verdict_status = "abstained"
  return answer
}()

extension Diagnosis {
  func with(_ edit: (inout Diagnosis) -> Void) -> Diagnosis {
    var copy = self
    edit(&copy)
    return copy
  }

  func region(_ edit: (inout Diagnosis.Detection) -> Void) -> Diagnosis {
    with { if $0.detection != nil { edit(&$0.detection!) } }
  }
}

/// The JSON of a value, to compare answers field by field.
func json<T: Encodable>(_ value: T) -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
}

func liveRow(
  _ id: Int, _ response: Diagnosis?, confirmed: Bool? = nil, box: Box = resultBox,
  second: LiveLeafView? = nil, band: Int? = nil, pending: Bool = false
) -> LiveLeafRow {
  LiveLeafRow(
    liveLeaf(id, response, confirmed: confirmed, box: box, second: second, band: band),
    pending: pending)
}

/// `confirmed` is the review's word. Without it, the photo alone decides.
func liveLeaf(
  _ id: Int, _ response: Diagnosis?, confirmed: Bool? = nil, box: Box = resultBox,
  second: LiveLeafView? = nil, band: Int? = nil
) -> LiveScanLeaf {
  LiveScanLeaf(
    id: id, box: box, response: response,
    confirmed: confirmed ?? (response?.canConfirmLeaf(box) == true), band: band, second: second)
}

func liveView(_ response: Diagnosis?, confirmed: Bool? = nil, box: Box = resultBox) -> LiveLeafView {
  LiveLeafView(
    box: box, response: response,
    confirmed: confirmed ?? (response?.canConfirmLeaf(box) == true))
}

/// SHA-256 for the tests of the model files: the app has CryptoKit, this package has none here.
func testSha256(_ data: Data) -> String {
  let k: [UInt32] = {
    func root(_ value: Double, _ power: Double) -> UInt32 {
      let part = pow(value, power)
      return UInt32((part - part.rounded(.down)) * 4_294_967_296)
    }
    var primes = [Int]()
    var next = 2
    while primes.count < 64 {
      if !primes.contains(where: { next % $0 == 0 }) { primes.append(next) }
      next += 1
    }
    return primes.map { root(Double($0), 1.0 / 3) }
  }()
  var h: [UInt32] = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab,
    0x5be0_cd19,
  ]
  var bytes = [UInt8](data)
  let bits = UInt64(bytes.count) * 8
  bytes.append(0x80)
  while bytes.count % 64 != 56 { bytes.append(0) }
  bytes += (0..<8).map { UInt8(truncatingIfNeeded: bits >> (56 - 8 * UInt64($0))) }
  func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
  for block in stride(from: 0, to: bytes.count, by: 64) {
    var w = (0..<16).map { i -> UInt32 in
      (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(bytes[block + i * 4 + $1]) }
    }
    for i in 16..<64 {
      let a = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ w[i - 15] >> 3
      let b = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ w[i - 2] >> 10
      w.append(w[i - 16] &+ a &+ w[i - 7] &+ b)
    }
    var v = h
    for i in 0..<64 {
      let s1 = rotate(v[4], 6) ^ rotate(v[4], 11) ^ rotate(v[4], 25)
      let choice = v[4] & v[5] ^ ~v[4] & v[6]
      let t1 = v[7] &+ s1 &+ choice &+ k[i] &+ w[i]
      let s0 = rotate(v[0], 2) ^ rotate(v[0], 13) ^ rotate(v[0], 22)
      let majority = v[0] & v[1] ^ v[0] & v[2] ^ v[1] & v[2]
      v = [t1 &+ s0 &+ majority, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
    }
    for i in 0..<8 { h[i] = h[i] &+ v[i] }
  }
  return h.map { String(format: "%08x", $0) }.joined()
}

/// A folder of its own for one test, gone when the test ends.
func scratchFolder(_ test: XCTestCase) -> URL {
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("live-\(UUID().uuidString)", isDirectory: true)
  test.addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  return folder
}
