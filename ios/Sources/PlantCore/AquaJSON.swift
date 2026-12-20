import Foundation

/// JSON with every number kept as the text the server sent. The Aqua sidecar's digest is
/// taken over its canonical form, and a number read into a Double could print differently
/// from the server's `json.dumps` (Android's `AquaModelManager` keeps the text for the same
/// reason).
indirect enum AquaJSON: Equatable {
  case object([String: AquaJSON])
  case array([AquaJSON])
  case string(String)
  case number(String)
  case bool(Bool)
  case null

  static func parse(_ data: Data) throws -> AquaJSON {
    var parser = Parser(bytes: [UInt8](data))
    let value = try parser.value(depth: 0)
    parser.skipSpace()
    guard parser.index == parser.bytes.count else { throw APIError.invalid }
    return value
  }

  subscript(key: String) -> AquaJSON? {
    if case .object(let members) = self { return members[key] }
    return nil
  }

  var string: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  /// A JSON number only, never a string that looks like one.
  var number: Double? {
    if case .number(let text) = self { return Double(text) }
    return nil
  }

  var bool: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  var array: [AquaJSON]? {
    if case .array(let values) = self { return values }
    return nil
  }

  /// Python's `json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`,
  /// the form the server hashes (`server/bundle.py`, `_canonical_json`).
  var canonical: String {
    switch self {
    case .null: return "null"
    case .bool(let value): return value ? "true" : "false"
    case .number(let text): return text
    case .string(let value): return Self.quoted(value)
    case .array(let values): return "[" + values.map(\.canonical).joined(separator: ",") + "]"
    case .object(let members):
      // Python sorts keys by code point.
      let keys = members.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
      return "{" + keys.map { Self.quoted($0) + ":" + members[$0]!.canonical }.joined(separator: ",")
        + "}"
    }
  }

  /// Python's `encode_basestring`: quotes, backslashes and control characters escaped,
  /// everything else (non-ASCII included) as it is.
  private static func quoted(_ value: String) -> String {
    var out = "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      default:
        if scalar.value < 0x20 {
          let hex = String(scalar.value, radix: 16)
          out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    return out + "\""
  }

  /// A strict RFC 8259 reader: no comments, no trailing commas, no NaN.
  private struct Parser {
    let bytes: [UInt8]
    var index = 0

    mutating func skipSpace() {
      while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    mutating func value(depth: Int) throws -> AquaJSON {
      guard depth < 64 else { throw APIError.invalid }
      skipSpace()
      guard index < bytes.count else { throw APIError.invalid }
      switch bytes[index] {
      case UInt8(ascii: "{"): return try object(depth: depth)
      case UInt8(ascii: "["): return try array(depth: depth)
      case UInt8(ascii: "\""): return .string(try string())
      case UInt8(ascii: "t"):
        try literal("true")
        return .bool(true)
      case UInt8(ascii: "f"):
        try literal("false")
        return .bool(false)
      case UInt8(ascii: "n"):
        try literal("null")
        return .null
      default: return .number(try number())
      }
    }

    private mutating func expect(_ byte: Character) throws {
      skipSpace()
      guard index < bytes.count, bytes[index] == byte.asciiValue else { throw APIError.invalid }
      index += 1
    }

    private mutating func next(is byte: Character) -> Bool {
      skipSpace()
      guard index < bytes.count, bytes[index] == byte.asciiValue else { return false }
      index += 1
      return true
    }

    private mutating func object(depth: Int) throws -> AquaJSON {
      index += 1
      var members = [String: AquaJSON]()
      if next(is: "}") { return .object(members) }
      repeat {
        skipSpace()
        guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else {
          throw APIError.invalid
        }
        let key = try string()
        try expect(":")
        // A repeated key keeps the last value, as Python's json.loads does.
        members[key] = try value(depth: depth + 1)
      } while next(is: ",")
      try expect("}")
      return .object(members)
    }

    private mutating func array(depth: Int) throws -> AquaJSON {
      index += 1
      var values = [AquaJSON]()
      if next(is: "]") { return .array(values) }
      repeat {
        values.append(try value(depth: depth + 1))
      } while next(is: ",")
      try expect("]")
      return .array(values)
    }

    private mutating func literal(_ word: String) throws {
      let expected = [UInt8](word.utf8)
      guard index + expected.count <= bytes.count,
        Array(bytes[index..<index + expected.count]) == expected
      else { throw APIError.invalid }
      index += expected.count
    }

    private func digit(_ at: Int) -> Bool {
      at < bytes.count && (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[at])
    }

    /// `-? (0 | [1-9][0-9]*) (.[0-9]+)? ([eE][+-]?[0-9]+)?`, returned as written.
    private mutating func number() throws -> String {
      let start = index
      if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
      guard digit(index) else { throw APIError.invalid }
      if bytes[index] == UInt8(ascii: "0") {
        index += 1
      } else {
        while digit(index) { index += 1 }
      }
      if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
        index += 1
        guard digit(index) else { throw APIError.invalid }
        while digit(index) { index += 1 }
      }
      if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
        index += 1
        if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
          index += 1
        }
        guard digit(index) else { throw APIError.invalid }
        while digit(index) { index += 1 }
      }
      return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func hex4() throws -> UInt32 {
      guard index + 4 <= bytes.count,
        let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
      else { throw APIError.invalid }
      index += 4
      return value
    }

    private mutating func string() throws -> String {
      index += 1
      var out = [UInt8]()
      while true {
        guard index < bytes.count else { throw APIError.invalid }
        let byte = bytes[index]
        index += 1
        switch byte {
        case UInt8(ascii: "\""):
          guard let text = String(bytes: out, encoding: .utf8) else { throw APIError.invalid }
          return text
        case UInt8(ascii: "\\"):
          guard index < bytes.count else { throw APIError.invalid }
          let escape = bytes[index]
          index += 1
          switch escape {
          case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
          case UInt8(ascii: "b"): out.append(0x08)
          case UInt8(ascii: "f"): out.append(0x0C)
          case UInt8(ascii: "n"): out.append(0x0A)
          case UInt8(ascii: "r"): out.append(0x0D)
          case UInt8(ascii: "t"): out.append(0x09)
          case UInt8(ascii: "u"):
            var code = try hex4()
            if (0xD800...0xDBFF).contains(code) {
              guard index + 2 <= bytes.count, bytes[index] == UInt8(ascii: "\\"),
                bytes[index + 1] == UInt8(ascii: "u")
              else { throw APIError.invalid }
              index += 2
              let low = try hex4()
              guard (0xDC00...0xDFFF).contains(low) else { throw APIError.invalid }
              code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
            }
            guard let scalar = Unicode.Scalar(code) else { throw APIError.invalid }
            out.append(contentsOf: Array(String(Character(scalar)).utf8))
          default: throw APIError.invalid
          }
        default:
          guard byte >= 0x20 else { throw APIError.invalid }
          out.append(byte)
        }
      }
    }
  }
}
