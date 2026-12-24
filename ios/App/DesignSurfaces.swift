import SwiftUI

// Content surfaces and page scaffolding: Android's opaque tonal cards, the tinted status
// panels, icon badges, dividers, page headers and the sheet layouts. None of this is glass;
// see the catalogue in Design.swift.

extension View {
  /// `App.GlassCard` on Android (an opaque panel despite the name): padded, full width,
  /// `surface_container_low` with the `card_stroke` hairline, `radius_lg`. A `tint` replaces
  /// the fill and drops the stroke (a tinted panel); prefer `statusPanel` for status colours.
  func card(_ tint: Color? = nil, corner: CGFloat = Radius.lg) -> some View {
    padding(Space.lg).frame(maxWidth: .infinity, alignment: .leading)
      .background(
        tint ?? tone("surface_container_low"),
        in: RoundedRectangle(cornerRadius: corner, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: corner, style: .continuous)
          .strokeBorder(tint == nil ? tone("card_stroke") : Color.clear, lineWidth: Stroke.hairline)
      )
  }

  /// `App.GlassCard` (`surface_container_low`) or `App.GlassCard.Strong` (`surface_container`):
  /// full width, `card_stroke` hairline, `radius_lg`, `space_lg` padding unless told otherwise.
  func surfaceCard(strong: Bool = false, padding inset: CGFloat = Space.lg) -> some View {
    padding(inset).frame(maxWidth: .infinity, alignment: .leading)
      .background(
        strong ? tone("surface_container") : tone("surface_container_low"),
        in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
      )
  }

  /// A plain white card (`item_plant_card`, the Home identify card): `surface`, `radius_lg`,
  /// no stroke, `space_lg` padding.
  func plainCard(padding inset: CGFloat = Space.lg) -> some View {
    padding(inset).frame(maxWidth: .infinity, alignment: .leading)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
  }

  /// `App.ForumCard`: `surface_container_low`, 20 corners, the softer `forum_card_stroke`.
  /// No padding: the feed card pads its own rows so photos can run edge to edge.
  func forumCard() -> some View {
    frame(maxWidth: .infinity, alignment: .leading)
      .background(
        tone("surface_container_low"),
        in: RoundedRectangle(cornerRadius: Radius.forumCard, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Radius.forumCard, style: .continuous)
          .strokeBorder(tone("forum_card_stroke"), lineWidth: Stroke.hairline)
      )
      .clipShape(RoundedRectangle(cornerRadius: Radius.forumCard, style: .continuous))
  }

  /// `SectionUiKit.sectionCard`: the panel of a collapsible section body. `surface`,
  /// `radius_md`, `card_stroke`, 14 padding.
  func sectionCard() -> some View {
    padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
      )
  }

  /// A status panel: the `_bg` colour of a status (healthy, disease, warning, neutral),
  /// `radius_lg`, `space_lg` padding. Text on it stays in the page ink.
  func statusPanel(_ status: StatusTone, corner: CGFloat = Radius.lg) -> some View {
    padding(Space.lg).frame(maxWidth: .infinity, alignment: .leading)
      .background(status.fill, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
  }

  /// The page colour (`background`) behind a screen, lists included.
  func pageBackground() -> some View {
    scrollContentBackground(.hidden)
      .background(tone("background").ignoresSafeArea())
  }

  /// A pushed screen: Android's toolbar as the navigation bar. The title is
  /// `TextAppearance.App.Toolbar` in the page ink, no coloured band; actions go in
  /// `.toolbar` as usual. The tab bar goes away, as Android's bottom navigation does on
  /// every screen that is not a tab.
  func pageTitle(_ title: String) -> some View {
    navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Text(title).appFont(.toolbar).foregroundStyle(ink).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
        }
      }
      .pushedPage()
      .pageBackground()
  }

  /// A pushed screen that draws its own navigation bar content: no tab bar under it.
  func pushedPage() -> some View {
    toolbar(.hidden, for: .tabBar)
  }

  /// The root of a tab whose header is drawn in the page (`PageHeader`), as on Android's
  /// tabs: page background and no navigation bar. Pushed screens still get theirs.
  func tabPage() -> some View {
    toolbar(.hidden, for: .navigationBar).pageBackground()
  }
}

/// An icon on a tinted rounded square or circle (`bg_icon_circle`, `bg_thumb_rounded`,
/// `bg_category_*`). Android's sizes: 32/18 (fact rows), 34/20 (section rows), 48/24
/// (cards), 64/32 (dialogs), 72/36 (sheets).
struct IconBadge: View {
  let icon: String
  var size: CGFloat = 48
  var iconSize: CGFloat? = nil
  var tint: Color = leaf
  var fill: Color = tone("icon_bg")
  var rounded: Bool = false

  var body: some View {
    Icon(icon, size: iconSize ?? (size / 2).rounded())
      .foregroundStyle(tint)
      .frame(width: size, height: size)
      .background(fill, in: shape)
      .accessibilityHidden(true)
  }

  private var shape: AnyShape {
    rounded
      ? AnyShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
      : AnyShape(Circle())
  }
}

/// A 1pt rule in `divider` between rows of a card (`View` with `@color/divider`).
struct Hairline: View {
  var body: some View {
    Rectangle().fill(tone("divider")).frame(height: Stroke.hairline)
      .frame(maxWidth: .infinity).accessibilityHidden(true)
  }
}

/// The plain page header of a tab (Home, Community, Garden, Profile on Android): the
/// title in `TextAppearance.App.Toolbar` and page ink, actions beside it, supporting text
/// below. It scrolls with the page.
struct PageHeader<Actions: View>: View {
  let title: String
  var subtitle: String? = nil
  let actions: Actions

  init(_ title: String, subtitle: String? = nil, @ViewBuilder actions: () -> Actions) {
    self.title = title
    self.subtitle = subtitle
    self.actions = actions()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      AdaptiveRow(spacing: Space.xs) {
        Text(title).appFont(.toolbar).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        HStack(spacing: Space.xs) { actions }
      }
      .frame(minHeight: 40)
      if let subtitle {
        Text(subtitle).appFont(.body).foregroundStyle(ink)
      }
    }
    // No space above: the status bar area already holds the header clear of the clock, so
    // the title sits where a pushed page's navigation bar title sits.
    .padding(.horizontal, Space.gutter)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension PageHeader where Actions == EmptyView {
  init(_ title: String, subtitle: String? = nil) {
    self.init(title, subtitle: subtitle) { EmptyView() }
  }
}

/// A 44pt icon button of a page header (the bell on Home, search on Garden): the icon in
/// the page ink, with an optional count badge in its corner.
struct HeaderIconButton: View {
  let icon: String
  let label: String
  var badge: Int = 0
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Icon(icon, size: 24).foregroundStyle(ink)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
          if badge > 0 { CountBadge(count: badge).offset(x: -4, y: 4) }
        }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(label))
    .accessibilityValue(Text(badge > 0 ? "\(badge)" : ""))
  }
}

/// Android's bottom sheet as an iPhone sheet: a title row with a close button, scrolling
/// content, and the sheet's buttons at the bottom. Present it with `.sheet` and choose
/// detents there (`.presentationDetents([.medium, .large])`). The sheet itself is the
/// system's glass; content stays opaque components.
struct SheetScaffold<Content: View, Buttons: View>: View {
  @EnvironmentObject private var s: Store
  let title: String
  var close: (() -> Void)?
  let content: Content
  let buttons: Buttons

  init(
    _ title: String, close: (() -> Void)? = nil, @ViewBuilder content: () -> Content,
    @ViewBuilder buttons: () -> Buttons
  ) {
    self.title = title
    self.close = close
    self.content = content()
    self.buttons = buttons()
  }

  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    VStack(spacing: 0) {
      if !size.isAccessibilitySize { heading }
      ScrollView {
        if size.isAccessibilitySize { heading }
        VStack(alignment: .leading, spacing: Space.lg) { content }
          .padding(.horizontal, Space.xl2).padding(.bottom, Space.lg)
          .frame(maxWidth: .infinity, alignment: .leading)
        if size.isAccessibilitySize { footer }
      }
      .scrollDismissesKeyboard(.interactively)
      if !size.isAccessibilitySize { footer }
    }
  }

  private var heading: some View {
    HStack(spacing: Space.md) {
      Text(title).appFont(.titleLarge).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      if let close {
        Button(action: close) {
          Icon("ic_close", size: 20).foregroundStyle(ink).frame(width: 44, height: 44)
        }
        .glassButton()
        .buttonBorderShape(.circle)
        .accessibilityLabel(Text(s.r("close")))
        .accessibilityIdentifier("sheetClose")
      }
    }
    .padding(.horizontal, Space.xl2).padding(.top, Space.xl2).padding(.bottom, Space.md)
  }

  private var footer: some View {
    VStack(spacing: Space.sm) { buttons }
      .padding(.horizontal, Space.xl2).padding(.bottom, Space.lg)
  }
}

extension SheetScaffold where Buttons == EmptyView {
  init(_ title: String, close: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
    self.init(title, close: close, content: content) { EmptyView() }
  }
}

/// Android's input dialog (a Material dialog holding text fields) as a short sheet: a
/// navigation bar with Cancel and the confirm action, an optional message, the fields.
/// Present it with `.sheet`; it asks for the medium and large detents itself.
struct FormSheet<Content: View>: View {
  @EnvironmentObject private var s: Store
  let title: String
  var message: String? = nil
  let confirm: String
  var confirmEnabled: Bool = true
  let cancel: () -> Void
  let done: () -> Void
  let content: Content

  init(
    _ title: String, message: String? = nil, confirm: String, confirmEnabled: Bool = true,
    cancel: @escaping () -> Void, done: @escaping () -> Void, @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.message = message
    self.confirm = confirm
    self.confirmEnabled = confirmEnabled
    self.cancel = cancel
    self.done = done
    self.content = content()
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          if let message { Text(message).appFont(.body).foregroundStyle(ink) }
          content
        }
        .padding(.horizontal, Space.xl2).padding(.vertical, Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollDismissesKeyboard(.interactively)
      .pageTitle(title)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(s.r("cancel"), action: cancel).accessibilityIdentifier("formCancel")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(confirm, action: done).disabled(!confirmEnabled)
            .accessibilityIdentifier("formConfirm")
        }
      }
    }
    .sheetMessages()
    .presentationDetents([.medium, .large])
  }
}
