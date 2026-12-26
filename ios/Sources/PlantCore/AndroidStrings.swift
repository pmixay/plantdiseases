import Foundation

/// Android's string resources (`AndroidStrings.json`, written by `android_resources.py`):
/// getString, getQuantityString and getStringArray for both languages.
struct AndroidStrings: Decodable {
  struct Table: Decodable {
    let strings: [String: String]
    let plurals: [String: [String: String]]
    let arrays: [String: [String]]
  }

  let en: Table
  let ru: Table

  init?(contentsOf url: URL) {
    guard let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(AndroidStrings.self, from: data)
    else { return nil }
    self = decoded
  }

  private func table(_ russian: Bool) -> Table { russian ? ru : en }

  /// getString: the text for the language, formatted with the arguments. An unknown name
  /// returns the name itself, so a mistake is visible on screen and in tests.
  func text(_ name: String, russian: Bool, _ args: [Any] = []) -> String {
    guard let pattern = table(russian).strings[name] else { return name }
    return Self.format(pattern, args)
  }

  /// getQuantityString: picks the plural form for `count`, then formats with `args`.
  func quantity(_ name: String, _ count: Int, russian: Bool, _ args: [Any] = []) -> String {
    guard let forms = table(russian).plurals[name] else { return name }
    let key = Self.category(count, russian: russian)
    guard let pattern = forms[key] ?? forms["other"] else { return name }
    return Self.format(pattern, args)
  }

  /// getStringArray. Unknown name: empty array.
  func list(_ name: String, russian: Bool) -> [String] {
    table(russian).arrays[name] ?? []
  }

  /// Any of strings, plurals, arrays.
  func has(_ name: String) -> Bool {
    en.strings[name] != nil || en.plurals[name] != nil || en.arrays[name] != nil
  }

  func hasString(_ name: String) -> Bool { en.strings[name] != nil }
  func hasPlural(_ name: String) -> Bool { en.plurals[name] != nil }
  func hasArray(_ name: String) -> Bool { en.arrays[name] != nil }

  /// CLDR plural category for an integer: "one", "few", "many" or "other".
  static func category(_ count: Int, russian: Bool) -> String {
    let n = count.magnitude
    guard russian else { return n == 1 ? "one" : "other" }
    let last = n % 10
    let lastTwo = n % 100
    if last == 1 && lastTwo != 11 { return "one" }
    if (2...4).contains(last) && !(12...14).contains(lastTwo) { return "few" }
    return "many"
  }
}

// MARK: - java.util.Formatter subset

extension AndroidStrings {
  /// One parsed `%[index$][flags][width][.precision]conversion`.
  private struct Spec {
    var index: Int?
    var left = false
    var zero = false
    var width = 0
    var precision: Int?
    var conversion: Character = "s"
    var text = ""
  }

  /// The subset of java.util.Formatter the Android strings use: `%s %S %d %x %X %f`, explicit
  /// and sequential argument indexes (counted independently, as Java does), `-` and `0`
  /// flags, width, precision, `%%` and `%n`. A specifier it does not know, or one whose
  /// argument is missing, stays in the text as written. It never crashes.
  static func format(_ pattern: String, _ args: [Any]) -> String {
    guard pattern.contains("%") else { return pattern }
    let chars = Array(pattern)
    var out = ""
    var next = 0
    var i = 0
    while i < chars.count {
      guard chars[i] == "%" else {
        out.append(chars[i])
        i += 1
        continue
      }
      guard let spec = parse(chars, at: i) else {
        out.append("%")
        i += 1
        continue
      }
      i += spec.text.count
      switch spec.conversion {
      case "%":
        out.append("%")
      case "n":
        out.append("\n")
      default:
        let position: Int
        if let index = spec.index {
          position = index - 1
        } else {
          position = next
          next += 1
        }
        if position < 0 || position >= args.count {
          out.append(spec.text)
        } else if let text = render(args[position], spec) {
          out.append(text)
        } else {
          out.append(spec.text)
        }
      }
    }
    return out
  }

  private static func parse(_ chars: [Character], at start: Int) -> Spec? {
    var spec = Spec()
    var i = start + 1
    func digits() -> Int? {
      var value: Int?
      while i < chars.count, let d = chars[i].wholeNumberValue, chars[i].isASCII {
        value = (value ?? 0) * 10 + d
        i += 1
        if (value ?? 0) > 1000 { return nil }
      }
      return value
    }
    // An index is digits followed by "$"; otherwise those digits belong to flags and width.
    let save = i
    if let n = digits(), i < chars.count, chars[i] == "$" {
      spec.index = n
      i += 1
    } else {
      i = save
    }
    while i < chars.count, chars[i] == "-" || chars[i] == "0" {
      if chars[i] == "-" { spec.left = true } else { spec.zero = true }
      i += 1
    }
    if let w = digits() { spec.width = w }
    if i < chars.count, chars[i] == "." {
      i += 1
      guard let p = digits() else { return nil }
      spec.precision = p
    }
    guard i < chars.count, "sSdxXfn%".contains(chars[i]) else { return nil }
    spec.conversion = chars[i]
    i += 1
    spec.text = String(chars[start..<i])
    return spec
  }

  private static func render(_ arg: Any, _ spec: Spec) -> String? {
    var body: String
    var number = false
    switch spec.conversion {
    case "d":
      guard let value = integer(arg) else { return nil }
      body = String(value)
      number = true
    case "x", "X":
      guard let value = integer(arg) else { return nil }
      body = String(value, radix: 16, uppercase: spec.conversion == "X")
      number = true
    case "f":
      guard let value = double(arg) else { return nil }
      body = String(format: "%.\(spec.precision ?? 6)f", value)
      number = true
    case "S":
      body = String(describing: arg).uppercased()
    default:
      body = String(describing: arg)
      if let p = spec.precision { body = String(body.prefix(p)) }
    }
    guard body.count < spec.width else { return body }
    let gap = spec.width - body.count
    if spec.left { return body + String(repeating: " ", count: gap) }
    if spec.zero && number {
      let negative = body.hasPrefix("-")
      let digits = negative ? String(body.dropFirst()) : body
      return (negative ? "-" : "") + String(repeating: "0", count: gap) + digits
    }
    return String(repeating: " ", count: gap) + body
  }

  private static func integer(_ arg: Any) -> Int? {
    if let value = arg as? Int { return value }
    if let value = arg as? any BinaryInteger { return Int(exactly: value) }
    return nil
  }

  private static func double(_ arg: Any) -> Double? {
    if let value = arg as? Double { return value }
    if let value = arg as? Float { return Double(value) }
    if let value = integer(arg) { return Double(value) }
    return nil
  }
}
