import Foundation

/// The light markup of the AI replies: `**bold**` runs and `[[doc:class_key]]` links to a
/// guide page.
enum MarkupText {
  enum Piece: Equatable {
    case text(String)
    case bold(String)
    case guide(String)
  }

  static func pieces(_ raw: String) -> [Piece] {
    var result = [Piece]()
    var rest = Substring(raw)
    func push(_ piece: Piece) {
      if case .text(let new) = piece, case .text(let old)? = result.last {
        result[result.count - 1] = .text(old + new)
      } else {
        result.append(piece)
      }
    }
    while !rest.isEmpty {
      if rest.hasPrefix("**"), let end = rest.dropFirst(2).range(of: "**") {
        let inner = rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound]
        if !inner.isEmpty, !inner.contains("\n") { push(.bold(String(inner))) }
        rest = rest[end.upperBound...]
      } else if rest.hasPrefix("[[doc:") || rest.hasPrefix("[doc:") {
        let open = rest.hasPrefix("[[") ? "[[doc:" : "[doc:"
        let close = rest.hasPrefix("[[") ? "]]" : "]"
        let after = rest.dropFirst(open.count)
        if let end = after.range(of: close) {
          let key = after[..<end.lowerBound].trimmingCharacters(in: .whitespaces)
          if GuideTopics.topic(forClass: key) != nil { push(.guide(key)) }
          rest = after[end.upperBound...]
        } else {
          push(.text(String(rest.removeFirst())))
        }
      } else {
        push(.text(String(rest.removeFirst())))
      }
    }
    return result
  }

  /// The text with the marks taken out. A guide link reads as the class name.
  static func plain(_ raw: String) -> String {
    var text = ""
    for piece in pieces(raw) {
      switch piece {
      case .text(let t), .bold(let t): text += t
      case .guide(let key): text += names[key]?[0] ?? key
      }
    }
    return text.replacingOccurrences(of: "\n- ", with: "\n- ")
      .replacingOccurrences(of: "## ", with: "").replacingOccurrences(of: "# ", with: "")
  }
}
