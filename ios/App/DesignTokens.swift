import SwiftUI

// The design tokens: Android's spacing, radii, strokes, type scale and status colours, by
// their Android names (values/dimens.xml, values/themes.xml, values/colors.xml). The
// catalogue of what is built from them is the header comment of Design.swift.

/// `primary`: the app's accent, icon tints, selected states.
let leaf: Color = tone("primary")
/// `surface_container`: the soft green panel and placeholder fill.
let soft: Color = tone("surface_container")
/// `disease_red`: errors, destructive actions, overdue marks.
let danger: Color = tone("disease_red")
/// `on_surface`: the page ink. Every text uses it unless it sits on a coloured fill.
let ink: Color = tone("on_surface")
/// `on_surface_secondary`: the muted ink. Icon tints only, never text.
let mutedInk: Color = tone("on_surface_secondary")

/// `space_*` and `content_gutter` (values/dimens.xml). `xl2` is `space_2xl` and so on.
enum Space {
  static let xxs: CGFloat = 2
  static let xs: CGFloat = 4
  static let sm: CGFloat = 8
  static let md: CGFloat = 12
  static let lg: CGFloat = 16
  static let xl: CGFloat = 20
  static let xl2: CGFloat = 24
  static let xl3: CGFloat = 32
  static let xl4: CGFloat = 40
  /// `content_gutter`: the page's side margin. Cards inside keep `lg` padding.
  static let gutter: CGFloat = 16
}

/// Corner radii (values/dimens.xml and the shapes that state their own).
enum Radius {
  /// `radius_md`: text fields, section cards, thumbnails (`bg_thumb_rounded`).
  static let md: CGFloat = 16
  /// `radius_section_header`: the press shape of a collapsible header.
  static let sectionHeader: CGFloat = 12
  /// `radius_lg`: cards (`App.GlassCard`), panels, popup menus.
  static let lg: CGFloat = 22
  /// `ShapeAppearance.App.Button`: 24dp, almost a pill on a 48dp button.
  static let button: CGFloat = 24
  /// `App.ForumCard`.
  static let forumCard: CGFloat = 20
  /// `ShapeAppearance.App.ForumPhoto`, `bg_forum_solution_box`, `care_plan_chip_corner`.
  static let small: CGFloat = 12
  /// Material 3 chips (filter, assist).
  static let chip: CGFloat = 8
  /// `radius_round`.
  static let round: CGFloat = 999
}

/// Stroke widths.
enum Stroke {
  /// `glass_stroke_width`: card and chip outlines.
  static let hairline: CGFloat = 1
  /// Selected pill segment (`bg_pill_segment`), solution card.
  static let selected: CGFloat = 1.5
  /// Selected icon circle, lunar day ring, focused text field.
  static let focus: CGFloat = 2
}

/// Android text sizes (`text_*` in values/dimens.xml), in points before Dynamic Type.
enum TextSize {
  static let caption: CGFloat = 12
  static let bodySmall: CGFloat = 13
  static let body: CGFloat = 14
  static let titleSmall: CGFloat = 16
  static let title: CGFloat = 20
  static let headline: CGFloat = 24
}

/// The text styles of values/themes.xml and the sizes layouts set directly.
enum AppText {
  /// `TextAppearance.App.Toolbar`: 20, black. Page titles of tabs and pushed screens.
  case toolbar
  /// `TextAppearance.App.Headline`: 24, black. Empty-state titles, big numbers.
  case headline
  /// `text_title` bold: 20, bold. Sheet and dialog titles.
  case titleLarge
  /// `TextAppearance.App.Title`: 16, semibold. Card titles, row titles, home sections.
  case title
  /// `TextAppearance.App.Body`: 14, regular.
  case body
  /// 14, medium (`sans-serif-medium`): button labels, emphasised values, menu rows.
  case bodyMedium
  /// `text_body_sm`: 13, regular. Row subtitles, meta lines.
  case bodySmall
  /// `text_caption`: 12, bold. Every small text.
  case caption
  /// 12, regular: only the subtitle under a section header.
  case captionRegular
  /// `TextAppearance.App.Caption`: 12, bold, upper case, spaced.
  case captionCaps

  var size: CGFloat {
    switch self {
    case .toolbar, .titleLarge: return TextSize.title
    case .headline: return TextSize.headline
    case .title: return TextSize.titleSmall
    case .body, .bodyMedium: return TextSize.body
    case .bodySmall: return TextSize.bodySmall
    case .caption, .captionRegular, .captionCaps: return TextSize.caption
    }
  }

  var weight: Font.Weight {
    switch self {
    case .toolbar, .headline: return .black
    case .titleLarge, .caption, .captionCaps: return .bold
    case .title: return .semibold
    case .bodyMedium: return .medium
    case .body, .bodySmall, .captionRegular: return .regular
    }
  }

  /// The system style whose Dynamic Type curve the size follows.
  var scale: Font.TextStyle {
    switch self {
    case .toolbar, .titleLarge: return .title3
    case .headline: return .title2
    case .title: return .headline
    case .body, .bodyMedium: return .body
    case .bodySmall: return .subheadline
    case .caption, .captionRegular, .captionCaps: return .caption
    }
  }

  /// Android letter spacing in em, as points.
  var tracking: CGFloat {
    switch self {
    case .toolbar: return -0.01 * size
    case .headline: return -0.02 * size
    case .captionCaps: return 0.08 * size
    default: return 0
    }
  }
}

/// A fixed Android size that still grows and shrinks with the system text size.
struct AppFontModifier: ViewModifier {
  @ScaledMetric private var size: CGFloat
  private let weight: Font.Weight
  private let tracking: CGFloat
  private let upper: Bool

  init(
    size: CGFloat, weight: Font.Weight, relativeTo scale: Font.TextStyle,
    tracking: CGFloat = 0, upper: Bool = false
  ) {
    _size = ScaledMetric(wrappedValue: size, relativeTo: scale)
    self.weight = weight
    self.tracking = tracking
    self.upper = upper
  }

  func body(content: Content) -> some View {
    content
      .font(.system(size: size, weight: weight))
      .tracking(tracking)
      .textCase(upper ? .uppercase : nil)
  }
}

extension View {
  /// One of Android's text styles, scaled with Dynamic Type.
  func appFont(_ style: AppText) -> some View {
    modifier(
      AppFontModifier(
        size: style.size, weight: style.weight, relativeTo: style.scale,
        tracking: style.tracking, upper: style == .captionCaps))
  }

  /// A size a layout states directly (`android:textSize="18sp"`), scaled with Dynamic Type.
  func appFont(size: CGFloat, weight: Font.Weight = .regular) -> some View {
    modifier(AppFontModifier(size: size, weight: weight, relativeTo: .body))
  }
}

/// The four status colour pairs of colors.xml (`*_bg` fill, the strong colour for icons
/// and the text that sits on that fill), plus Android's neutral badge.
enum StatusTone {
  /// `healthy_green` on `healthy_green_bg`.
  case healthy
  /// `disease_red` on `disease_red_bg`.
  case disease
  /// `warning_amber` on `warning_amber_bg`.
  case warning
  /// `neutral_blue` on `neutral_blue_bg`.
  case neutral
  /// `on_surface` on `surface_container` (`Forum.Badge`).
  case plain
  /// `primary` on `primary_light`: the selected chip, the brand pill.
  case brand

  var fill: Color {
    switch self {
    case .healthy: return tone("healthy_green_bg")
    case .disease: return tone("disease_red_bg")
    case .warning: return tone("warning_amber_bg")
    case .neutral: return tone("neutral_blue_bg")
    case .plain: return tone("surface_container")
    case .brand: return tone("primary_light")
    }
  }

  var strong: Color {
    switch self {
    case .healthy: return tone("healthy_green")
    case .disease: return tone("disease_red")
    case .warning: return tone("warning_amber")
    case .neutral: return tone("neutral_blue")
    case .plain: return tone("on_surface")
    case .brand: return tone("primary")
    }
  }
}
