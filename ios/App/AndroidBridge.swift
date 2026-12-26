import SwiftUI

/// Android's texts, vector icons and colours by their Android resource names. They are read
/// from the files `android_resources.py` writes at generation (`App/AndroidStrings.json`
/// and `App/Android.xcassets`), never retyped in Swift.
extension AndroidStrings {
  /// Loaded once from the app bundle. When the file cannot be read every lookup answers the
  /// name it was asked for, so a missing file is visible on screen and does not crash.
  static let bundled: AndroidStrings? = {
    guard let url = Bundle.main.url(forResource: "AndroidStrings", withExtension: "json")
    else { return nil }
    return AndroidStrings(contentsOf: url)
  }()
}

extension Store {
  /// getString(R.string.name, args): the text in the app's language.
  func r(_ name: String, _ args: Any...) -> String {
    guard let strings = AndroidStrings.bundled else { return name }
    return strings.text(name, russian: russian, args)
  }

  /// getQuantityString(R.plurals.name, count, args). With no arguments the count itself is
  /// the one format argument.
  func rq(_ name: String, _ count: Int, _ args: Any...) -> String {
    guard let strings = AndroidStrings.bundled else { return name }
    let values: [Any] = args.isEmpty ? [count] : args
    return strings.quantity(name, count, russian: russian, values)
  }

  /// getStringArray(R.array.name).
  func ra(_ name: String) -> [String] {
    AndroidStrings.bundled?.list(name, russian: russian) ?? []
  }
}

/// An Android vector drawable. A one-ink icon takes the current foreground style; a picture
/// with several colours keeps its own, with its night variant in dark mode. `tinted` is
/// Android's `app:tint` on a picture with several colours (the disease icons in a tinted
/// badge): the whole shape is drawn in the current foreground style.
struct Icon: View {
  let name: String
  let size: CGFloat
  let tinted: Bool

  init(_ name: String, size: CGFloat = 24, tinted: Bool = false) {
    self.name = name
    self.size = size
    self.tinted = tinted
  }

  var body: some View {
    picture
      .resizable()
      .scaledToFit()
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }

  private var picture: Image {
    tinted ? Image(name).renderingMode(.template) : Image(name)
  }
}

/// The label of a menu row: the text and an Android icon before it. `Icon` hides itself
/// from accessibility, and a menu takes that for the whole row, which then has no name for
/// VoiceOver or a UI test. A menu row therefore uses the picture as it is.
struct MenuLabel: View {
  let text: String
  let icon: String

  init(_ text: String, icon: String) {
    self.text = text
    self.icon = icon
  }

  var body: some View {
    Label {
      Text(text)
    } icon: {
      Image(icon).renderingMode(.template)
    }
  }
}

/// An Android colour by its name in colors.xml, with its night value in dark mode.
func tone(_ name: String) -> Color {
  Color("color_" + name)
}
