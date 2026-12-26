import Foundation

/// Local checks before a request, ported from Android `ui/account/EmailAuthPolicy.kt` and
/// the account service's `app/nicknames.py`. The server stays authoritative: these only
/// catch mistakes early and say so next to the field.
enum AccountPolicy {
  static let passwordRange = 8...128
  static let codeLength = 6
  static let nicknameRange = 3...24
  /// A nickname can change once every 30 days (`NICKNAME_CHANGE_COOLDOWN`).
  static let nicknameInterval: TimeInterval = 30 * 86_400

  /// Mirrors the account service's public address shape without normalising or keeping it.
  static func emailIsValid(_ email: String) -> Bool {
    let candidate = email.trimmingCharacters(in: .whitespaces)
    let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    let local = String(parts[0])
    let allowedLocal = Set(
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.!#$%&'*+/=?^_`{|}~-")
    guard !local.isEmpty, local.count <= 64, !local.hasPrefix("."), !local.hasSuffix("."),
      !local.contains(".."), local.allSatisfy({ allowedLocal.contains($0) })
    else { return false }
    var rawDomain = String(parts[1])
    if rawDomain.hasSuffix(".") { rawDomain.removeLast() }
    guard let domain = Punycode.domainToASCII(rawDomain)?.lowercased() else { return false }
    let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2, domain.count <= 253, labels.allSatisfy(domainLabelIsValid) else {
      return false
    }
    return local.count + 1 + domain.count <= 254
  }

  private static func domainLabelIsValid(_ label: Substring) -> Bool {
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
    guard (1...63).contains(label.count), label.allSatisfy({ allowed.contains($0) }) else {
      return false
    }
    return label.first != "-" && label.last != "-"
  }

  /// Length in Unicode code points, as the server and Android count it.
  static func passwordIsValid(_ password: String) -> Bool {
    passwordRange.contains(password.unicodeScalars.count)
  }

  static func codeIsValid(_ code: String) -> Bool {
    let trimmed = code.trimmingCharacters(in: .whitespaces)
    return trimmed.count == codeLength && trimmed.allSatisfy { ("0"..."9").contains($0) }
  }

  enum Field: Equatable { case email, password, confirm, code, nickname }

  /// The first problem of a sign-in or registration form, with the field it belongs to.
  static func credentialIssue(email: String, password: String) -> (Field, AccountMessage)? {
    if !emailIsValid(email) { return (.email, .emailInvalid) }
    if !passwordIsValid(password) { return (.password, .passwordInvalid) }
    return nil
  }

  static func newPasswordIssue(_ password: String, confirm: String) -> (Field, AccountMessage)? {
    if !passwordIsValid(password) { return (.password, .passwordInvalid) }
    if password != confirm { return (.confirm, .passwordsDiffer) }
    return nil
  }

  private static let reserved: Set<String> = [
    "admin", "administrator", "moderator", "plantdiseases", "root", "support", "system",
    "админ", "модератор", "поддержка", "система",
  ]

  /// The account service's nickname rule: 3 to 24 characters after NFKC, letters of one
  /// script (Latin or Cyrillic), digits and `_`, at least one letter, not a reserved name.
  /// The server may still refuse a name it blocks or one that is taken.
  static func nicknameIssue(_ nickname: String) -> AccountMessage? {
    let display = nickname.precomposedStringWithCompatibilityMapping
    if display.trimmingCharacters(in: .whitespaces).isEmpty { return .nicknameRequired }
    guard nicknameRange.contains(display.unicodeScalars.count) else { return .nicknameInvalid }
    var scripts = Set<String>()
    var letter = false
    for scalar in display.unicodeScalars {
      let category = scalar.properties.generalCategory
      switch category {
      case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
        letter = true
        let name = scalar.properties.name ?? ""
        if name.contains("LATIN") {
          scripts.insert("latin")
        } else if name.contains("CYRILLIC") {
          scripts.insert("cyrillic")
        } else {
          return .nicknameInvalid
        }
      case .decimalNumber:
        continue
      default:
        if scalar != "_" { return .nicknameInvalid }
      }
    }
    guard letter, scripts.count == 1 else { return .nicknameInvalid }
    if reserved.contains(display.lowercased()) { return .nicknameInvalid }
    return nil
  }
}

/// RFC 3492 Punycode for internationalised domain names, so an address like
/// `name@пример.рф` is checked the way Android's `IDN.toASCII` checks it.
enum Punycode {
  static func domainToASCII(_ domain: String) -> String? {
    var labels = [String]()
    for label in domain.split(separator: ".", omittingEmptySubsequences: false) {
      let lower = label.lowercased()
      if lower.unicodeScalars.allSatisfy({ $0.isASCII }) {
        labels.append(lower)
      } else {
        guard let encoded = encode(lower) else { return nil }
        labels.append("xn--" + encoded)
      }
    }
    return labels.joined(separator: ".")
  }

  static func encode(_ input: String) -> String? {
    let base = 36
    let tMin = 1
    let tMax = 26
    let skew = 38
    let damp = 700
    let scalars = input.unicodeScalars.map { Int($0.value) }
    var output = scalars.filter { $0 < 0x80 }.map { Character(UnicodeScalar(UInt8($0))) }
    let basicCount = output.count
    var handled = basicCount
    if basicCount > 0 { output.append("-") }
    var n = 0x80
    var delta = 0
    var bias = 72

    func digit(_ d: Int) -> Character {
      Character(UnicodeScalar(UInt8(d < 26 ? d + 97 : d + 22)))
    }
    func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
      var delta = first ? delta / damp : delta / 2
      delta += delta / points
      var k = 0
      while delta > ((base - tMin) * tMax) / 2 {
        delta /= base - tMin
        k += base
      }
      return k + (base - tMin + 1) * delta / (delta + skew)
    }

    while handled < scalars.count {
      guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
      delta += (m - n) * (handled + 1)
      n = m
      for c in scalars {
        if c < n { delta += 1 }
        if c == n {
          var q = delta
          var k = base
          while true {
            let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
            if q < t { break }
            output.append(digit(t + (q - t) % (base - t)))
            q = (q - t) / (base - t)
            k += base
          }
          output.append(digit(q))
          bias = adapt(delta, handled + 1, handled == basicCount)
          delta = 0
          handled += 1
        }
      }
      delta += 1
      n += 1
    }
    return String(output)
  }
}
