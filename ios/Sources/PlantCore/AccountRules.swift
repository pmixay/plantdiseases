import Foundation

/// The community rules page (`android/app/src/main/assets/community_rules.html`, bundled as
/// `community_rules.html`) read into native blocks, as Android's `PrivacyPolicyParser`
/// does: `h1`, `h2`, `p` and `li` inside `<main>`, each with its text in `data-ru` and
/// `data-en`. The attribute values hold inline `<b>` and `<a href>` markup, so each opening
/// tag is read quote-aware instead of with a general HTML or XML parser.
struct RulesBlock: Equatable {
  enum Kind: Equatable { case title, updated, heading, paragraph, bullet }
  /// A piece of text with its inline style.
  struct Run: Equatable {
    var text: String
    var bold = false
    var link: URL? = nil
  }
  let kind: Kind
  let ru: [Run]
  let en: [Run]
  func runs(ru russian: Bool) -> [Run] { russian ? ru : en }
  func text(ru russian: Bool) -> String { runs(ru: russian).map(\.text).joined() }
}

enum RulesParser {
  private static let kinds: [String: RulesBlock.Kind] = [
    "h1": .title, "h2": .heading, "p": .paragraph, "li": .bullet,
  ]

  static func parse(_ html: String) -> [RulesBlock] {
    let text = Array(html)
    let start = find(Array("<main"), in: text, from: 0) ?? 0
    let end = find(Array("</main>"), in: text, from: start) ?? text.count
    var blocks = [RulesBlock]()
    var pos = start
    while pos < end {
      guard let open = text[pos..<end].firstIndex(of: "<") else { break }
      guard let name = tagName(text, at: open), let kind = kinds[name] else {
        pos = open + 1
        continue
      }
      let (attrs, contentStart) = openTag(text, from: open + 1 + name.count)
      let close = find(Array("</\(name)>"), in: text, from: contentStart) ?? end
      let inner = String(text[contentStart..<min(close, end)])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let ru = attrs["data-ru"] ?? inner
      let en = attrs["data-en"] ?? inner
      if !ru.trimmingCharacters(in: .whitespaces).isEmpty
        || !en.trimmingCharacters(in: .whitespaces).isEmpty
      {
        let updated =
          kind == .paragraph
          && (attrs["class"] ?? "").split(separator: " ").contains("updated")
        blocks.append(
          RulesBlock(kind: updated ? .updated : kind, ru: runs(ru), en: runs(en)))
      }
      pos = close + name.count + 3
    }
    return blocks
  }

  private static func find(_ needle: [Character], in text: [Character], from: Int) -> Int? {
    guard !needle.isEmpty, text.count >= needle.count, from <= text.count - needle.count else {
      return nil
    }
    var i = from
    while i <= text.count - needle.count {
      if text[i] == needle[0], Array(text[i..<(i + needle.count)]) == needle { return i }
      i += 1
    }
    return nil
  }

  private static func tagName(_ s: [Character], at lt: Int) -> String? {
    var i = lt + 1
    while i < s.count, s[i].isLetter || s[i].isNumber { i += 1 }
    let name = String(s[(lt + 1)..<i]).lowercased()
    let boundary = i >= s.count || s[i] == ">" || s[i] == "/" || s[i].isWhitespace
    return !name.isEmpty && boundary ? name : nil
  }

  /// Attributes of an opening tag up to its `>`, honouring quotes.
  private static func openTag(_ s: [Character], from: Int) -> ([String: String], Int) {
    var attrs = [String: String]()
    var i = from
    while i < s.count {
      while i < s.count, s[i].isWhitespace { i += 1 }
      if i >= s.count { break }
      if s[i] == ">" { return (attrs, i + 1) }
      if s[i] == "/" {
        i += 1
        continue
      }
      let nameStart = i
      while i < s.count, !s[i].isWhitespace, s[i] != "=", s[i] != ">" { i += 1 }
      let name = String(s[nameStart..<i]).lowercased()
      while i < s.count, s[i].isWhitespace { i += 1 }
      var value = ""
      if i < s.count, s[i] == "=" {
        i += 1
        while i < s.count, s[i].isWhitespace { i += 1 }
        if i < s.count, s[i] == "\"" || s[i] == "'" {
          let quote = s[i]
          i += 1
          let valueStart = i
          while i < s.count, s[i] != quote { i += 1 }
          value = String(s[valueStart..<min(i, s.count)])
          i += 1
        } else {
          let valueStart = i
          while i < s.count, !s[i].isWhitespace, s[i] != ">" { i += 1 }
          value = String(s[valueStart..<i])
        }
      }
      if !name.isEmpty { attrs[name] = entities(value) }
    }
    return (attrs, s.count)
  }

  static func entities(_ text: String) -> String {
    var out = text
    for (entity, value) in [
      ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
      ("&nbsp;", "\u{00A0}"), ("&laquo;", "«"), ("&raquo;", "»"), ("&amp;", "&"),
    ] {
      out = out.replacingOccurrences(of: entity, with: value)
    }
    return out
  }

  /// Inline markup to styled runs: `<b>`/`<strong>` bold, `<a href>` a link, other tags
  /// dropped, whitespace collapsed.
  static func runs(_ markup: String) -> [RulesBlock.Run] {
    let s = Array(markup)
    var result = [RulesBlock.Run]()
    var bold = 0
    var link: URL?
    var buffer = ""
    func flush() {
      guard !buffer.isEmpty else { return }
      let run = RulesBlock.Run(text: entities(buffer), bold: bold > 0, link: link)
      if var last = result.last, last.bold == run.bold, last.link == run.link {
        last.text += run.text
        result[result.count - 1] = last
      } else {
        result.append(run)
      }
      buffer = ""
    }
    var i = 0
    while i < s.count {
      if s[i] == "<", let close = s[i...].firstIndex(of: ">") {
        let tag = String(s[(i + 1)..<close]).trimmingCharacters(in: .whitespaces)
        let closing = tag.hasPrefix("/")
        let name = String(
          (closing ? tag.dropFirst() : Substring(tag)).prefix { $0.isLetter || $0.isNumber }
        ).lowercased()
        if name == "b" || name == "strong" {
          flush()
          bold += closing ? -1 : 1
          bold = max(0, bold)
        } else if name == "a" {
          flush()
          if closing {
            link = nil
          } else {
            let (attrs, _) = openTag(Array(tag.dropFirst(1)) + [">"], from: 0)
            link = attrs["href"].flatMap(URL.init(string:))
          }
        } else if name == "br" {
          buffer += " "
        }
        i = close + 1
        continue
      }
      let c = s[i]
      if c.isWhitespace {
        if !buffer.hasSuffix(" ") && !(buffer.isEmpty && (result.last?.text.hasSuffix(" ") ?? true)) {
          buffer += " "
        }
      } else {
        buffer.append(c)
      }
      i += 1
    }
    flush()
    if var last = result.last, last.text.hasSuffix(" ") {
      last.text.removeLast()
      result[result.count - 1] = last
    }
    return result.filter { !$0.text.isEmpty }
  }
}
