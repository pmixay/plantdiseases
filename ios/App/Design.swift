import SwiftUI
import UIKit

// THE DESIGN SYSTEM: Android's design system (values/themes.xml, styles*.xml, dimens.xml,
// colors.xml, drawable/bg_*.xml, ui/common) on Liquid Glass. Screens build only from these
// pieces and never restyle them locally. Colours, icons and texts come from the Android
// resources bridge by their Android names: tone(_:), Icon(_:size:tinted:), s.r(_:).
//
// CONTENT OR CONTROL, the one rule:
//  - Content is opaque, in Android's colours: cards, lists, rows, text, photos, and every
//    button, chip or field that sits in the flow of a page, card, form or sheet
//    (appButton, FilterChip, OutlinedField...).
//  - Controls that float above content are Liquid Glass: bars and toolbars, the tab bar,
//    floating action buttons, bottom action rows, chips and buttons over a photo or the
//    camera, the bottom message, sheets. The main floating action is tinted `primary`
//    (glassButton(prominent: true)). Glass never sits behind reading text in a page and
//    is never stacked on glass. Only this file calls the glass APIs, each with a fallback
//    before iOS 26.
//
// TOKENS (DesignTokens.swift)
//  tone(_:)               Android colour by name, light and night (the bridge).
//  leaf / soft / danger   `primary` / `surface_container` / `disease_red`.
//  ink / mutedInk         `on_surface` (all text) / `on_surface_secondary` (icon tints only).
//  Space.xxs...xl4        space_xxs 2, xs 4, sm 8, md 12, lg 16, xl 20, xl2 24, xl3 32, xl4 40.
//  Space.gutter           content_gutter 16: the page's side margin.
//  Radius.md/lg/...       radius_md 16, radius_lg 22, button 24, forumCard 20, small 12,
//                         chip 8, sectionHeader 12, round.
//  Stroke.hairline/...    glass_stroke_width 1, selected 1.5, focus 2.
//  TextSize.*             text_caption 12, body_sm 13, body 14, title_sm 16, title 20, headline 24.
//  .appFont(.toolbar)     TextAppearance.App.Toolbar 20 black: page titles.
//  .appFont(.headline)    TextAppearance.App.Headline 24 black: empty-state titles.
//  .appFont(.titleLarge)  20 bold: sheet and dialog titles.
//  .appFont(.title)       TextAppearance.App.Title 16 semibold: card and row titles.
//  .appFont(.body)        TextAppearance.App.Body 14.   .bodyMedium 14 medium (labels).
//  .appFont(.bodySmall)   text_body_sm 13: subtitles.   .caption 12 bold (all small text).
//  .appFont(.captionRegular)  12 regular, only under a section header.
//  .appFont(.captionCaps) TextAppearance.App.Caption: 12 bold upper case.
//  .appFont(size:weight:) a size a layout states directly (18sp...). All scale with
//                         Dynamic Type.
//  StatusTone             .healthy .disease .warning .neutral (colour + its _bg), .plain, .brand.
//
// SURFACES (DesignSurfaces.swift)
//  .card(tint?)           App.GlassCard (opaque): surface_container_low, card_stroke, 22, pad 16.
//  .surfaceCard(strong:)  App.GlassCard / App.GlassCard.Strong (surface_container).
//  .plainCard()           item_plant_card, Home identify card: surface, 22, no stroke.
//  .forumCard()           App.ForumCard: 20 corners, forum_card_stroke, no padding.
//  .sectionCard()         SectionUiKit.sectionCard: surface, 16 corners, card_stroke, pad 14.
//  .statusPanel(.disease) a tinted status panel in the status's _bg colour.
//  IconBadge(icon:)       bg_icon_circle / bg_thumb_rounded / bg_category_*: icon on icon_bg.
//  Hairline()             the 1pt `divider` rule between rows.
//
// PAGES (DesignSurfaces.swift, glass parts here)
//  PageHeader(title, subtitle:) { actions }  the plain tab header (Home, Community tabs).
//  HeaderIconButton(icon:label:badge:)       a 44pt header action (the Home bell).
//  .pushedPage()          a pushed screen with its own bar content: hides the tab bar.
//  .tabPage()             tab root: page background, no navigation bar (PageHeader instead).
//  .pageTitle(title)      pushed screen: navigation bar title in Toolbar type and page ink.
//  .pageBackground()      the `background` colour behind a page or List.
//  .floatingButton(...)   App.FAB / App.FAB.Extended as a glass button above the tab bar.
//  FloatingButton(...)    the same button, to place yourself.
//  ActionBar { }          Android's bottom button bar as a floating glass row.
//  .bottomBar { }         pins a bar (ActionBar, an input row) to the bottom of a page.
//  .softScrollEdges()     soft blur where scrolling content meets the bars.
//  .extendsUnderBars()    a header photo continues under the bars.
//  .tabBarShrinksOnScroll()  the tab bar minimises while scrolling down.
//  SheetScaffold(title, close:) { content } buttons: { }  Android bottom sheet as a sheet.
//  FormSheet(title, message:, confirm:, cancel:, done:) { fields }  Android input dialog.
//  .snackbar($message)    Snackbar/Toast: a glass message at the bottom, gone after 3 s.
//  Material dialogs with buttons only become .alert / .confirmationDialog (system).
//
// BUTTONS AND CHIPS (DesignControls.swift, glass parts here)
//  .appButton(.filled)    App.Button.Filled: primary, 48 high, 24 corners, 14 medium.
//  .appButton(.tonal / .outlined / .text / .dangerOutlined / .dangerFilled, fullWidth:)
//  ButtonLabel(text, icon:)  a button label with Android's 18pt leading icon.
//  MenuLabel(text, icon:)    the label of a menu row (never `Icon` there: it hides the row).
//  .glassButton(prominent:)  a glass button (floating controls only).
//  FilterChip(text, selected:, icon:, check:) { }   Material filter chip (chip_bg_color).
//  AssistChip(text, icon:) { }              Material assist / suggestion chip.
//  ChipFlow { chips }                       Android's ChipGroup: rows that wrap.
//  StatusPill(text, icon:, status:)         Forum.Pill / Forum.Badge status label.
//  CountBadge(count:)     the red count on an icon (tv_notifications_badge).
//  PhotoChip(text, icon:, prominent:)       Forum.PhotoLabel over a photo: glass.
//
// ROWS (DesignRows.swift)
//  SectionHeader(title:caption:action:run:) 16 bold title, regular caption, "See all".
//  LinkRow(icon:title:subtitle:)            item_profile_link_row card with chevron.
//  SectionRow(icon:title:subtitle:trailing:chevron:)  SectionUiKit.sectionRow.
//  FactRow(icon:label:value:)               SectionUiKit.factRow.
//  BulletRow(text:dot:)                     SectionUiKit.bulletRow.
//  ExpandableSection(title, icon:, expanded:) { }  ExpandableSectionAnimator card.
//  ChecklistRow(text:detail:done:toggle:)   a round-check task row.
//  MetricChip(icon:value:label:)            bg_care_plan_metric_chip.
//  StatTile(value:label:valueTint:)         Profile.StatTile.
//
// STATES (DesignRows.swift)
//  EmptyState(illustration:/icon:, title:, text:, action:, run:)  Android empty states.
//  OfflineNotice(text:)   OfflineNoticeView: the amber offline strip.
//  ErrorNotice(text:retry:)                 failed load panel with Retry.
//  ShimmerBlock(corner:)                    ShimmerFrameLayout placeholder.
//
// INPUTS (DesignControls.swift)
//  OutlinedField(label:text:error:helper:limit:multiline:)  App.TextInputLayout.Outlined.
//  SearchField(text:prompt:)                bg_forum_search capsule.
//  SegmentedChoice(options:selection:label:icon:look:)  .segmented (language) / .pill (plans).
//  ToggleRow(title:subtitle:isOn:)          switch row of the Profile settings card.
//  StepperRow(title:value:range:text:)      minus / value / plus.
//
// PHOTOS (DesignRows.swift)
//  BundledPhoto(name:), RemotePhoto(url:corner:), PhotoPlaceholder(): ic_plant_placeholder.
//  Avatar(name:url:size:) Forum.Avatar monogram or photo; no name: the ic_profile placeholder.

/// Preserve the children and their focus when larger type needs a column.
struct AdaptiveRow<Content: View>: View {
  @Environment(\.dynamicTypeSize) private var size
  var spacing: CGFloat = Space.sm
  @ViewBuilder var content: Content

  var body: some View {
    let layout = size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: spacing))
      : AnyLayout(HStackLayout(spacing: spacing))
    layout { content }
  }
}

/// Floating surfaces have opaque, high-contrast backgrounds with Reduce Transparency.
private struct GlassSurface: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  let corner: CGFloat?
  let tint: Color?
  let interactive: Bool

  func body(content: Content) -> some View {
    if let corner {
      let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
      if opaque {
        content.background(tone("surface"), in: shape)
      } else if #available(iOS 26.0, *) {
        content.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
      } else {
        content.background(.regularMaterial, in: shape)
      }
    } else if opaque {
      // Only the camera's white controls request a tinted capsule.
      content.background(tint == nil ? tone("surface") : Color.black, in: Capsule())
    } else if #available(iOS 26.0, *) {
      content.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: .capsule)
    } else {
      content.background(.regularMaterial, in: Capsule())
    }
  }
}

extension View {
  func glass(corner: CGFloat = Radius.lg, tint: Color? = nil, interactive: Bool = false)
    -> some View
  {
    modifier(GlassSurface(corner: corner, tint: tint, interactive: interactive))
  }

  func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
    modifier(GlassSurface(corner: nil, tint: tint, interactive: interactive))
  }

  /// The glass button of a floating control: glass on iOS 26 and later, bordered before.
  /// `prominent` is the main floating action and takes the accent (`primary`).
  @ViewBuilder
  func glassButton(prominent: Bool = false) -> some View {
    if #available(iOS 26.0, *) {
      if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
    } else {
      if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
    }
  }

  /// A bar pinned to the bottom of a scrolling page. On iOS 26 the page's scroll edge
  /// effect continues under it; before, it is a plain safe-area inset.
  @ViewBuilder
  func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
    if #available(iOS 26.0, *) {
      safeAreaBar(edge: .bottom) { bar() }
    } else {
      safeAreaInset(edge: .bottom) { bar() }
    }
  }

  /// Soft blur where scrolling content meets the bars, instead of a hard line.
  @ViewBuilder
  func softScrollEdges() -> some View {
    if #available(iOS 26.0, *) {
      scrollEdgeEffectStyle(.soft, for: .all)
    } else {
      self
    }
  }

  /// Lets a header photo continue, mirrored and blurred, under the bars around it.
  @ViewBuilder
  func extendsUnderBars() -> some View {
    if #available(iOS 26.0, *) {
      backgroundExtensionEffect()
    } else {
      self
    }
  }

  /// List section titles in the page ink, bold, instead of the system's grey small caps.
  func inkSectionTitles() -> some View { headerProminence(.increased) }

  /// The system draws a section footer grey: this keeps it a caption in the page ink.
  func inkFooter() -> some View { appFont(.caption).foregroundStyle(ink) }

  /// The tab bar shrinks while the page scrolls down and comes back on the way up.
  @ViewBuilder
  func tabBarShrinksOnScroll() -> some View {
    if #available(iOS 26.0, *) {
      tabBarMinimizeBehavior(.onScrollDown)
    } else {
      self
    }
  }

  /// Android's FAB (`App.FAB`, or `App.FAB.Extended` with a label) as a floating glass
  /// button in `primary`, at the bottom trailing corner above the tab bar, 16 from the
  /// side and 20 from the bottom as on Android.
  func floatingButton(
    icon: String, label: String? = nil, accessibilityLabel: String? = nil,
    identifier: String? = nil, action: @escaping () -> Void
  ) -> some View {
    overlay(alignment: .bottomTrailing) {
      FloatingButton(
        icon: icon, label: label, accessibilityLabel: accessibilityLabel,
        identifier: identifier, action: action
      )
      .padding(.trailing, Space.lg).padding(.bottom, Space.xl)
    }
  }

  /// Android's Snackbar and Toast: a short message on glass at the bottom of the screen,
  /// gone after `seconds` or on a tap. Set the binding to show a message.
  func snackbar(_ message: Binding<String?>, seconds: Double = 3) -> some View {
    modifier(SnackbarModifier(message: message, seconds: seconds))
  }
}

/// The role of the scanner tab. From iOS 27 the tab bar can show a prominent tab as its
/// own button; the app keeps the scanner in the middle of the five tabs as on Android, so
/// it does not use it. Kept for screens that refer to it.
var scannerTabRole: TabRole? { nil }

/// Groups neighbouring glass controls so they share one sampling region and merge when
/// they touch. Before iOS 26 it is only a container.
struct GlassGroup<Content: View>: View {
  var spacing: CGFloat? = nil
  @ViewBuilder var content: Content
  var body: some View {
    if #available(iOS 26.0, *) {
      GlassEffectContainer(spacing: spacing) { content }
    } else {
      content
    }
  }
}

/// Android's bottom button bar as a floating row of glass buttons (`glassButton()`),
/// grouped so they sample the page together: there is no second glass surface behind
/// them. Before iOS 26 a material bar carries them.
struct ActionBar<Content: View>: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @ViewBuilder var content: Content
  var body: some View {
    if opaque {
      AdaptiveRow(spacing: 10) { content }
        .padding(10).frame(maxWidth: .infinity)
        .background(tone("surface"))
    } else if #available(iOS 26.0, *) {
      GlassEffectContainer(spacing: 10) {
        AdaptiveRow(spacing: 10) { content }
      }
      .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
    } else {
      AdaptiveRow(spacing: 10) { content }
        .padding(10).frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, Space.lg).padding(.bottom, 6)
    }
  }
}

/// Android's FAB as a glass button tinted `primary`: round with only an icon, a capsule
/// with the icon and a label (extended FAB).
struct FloatingButton: View {
  let icon: String
  var label: String? = nil
  var accessibilityLabel: String? = nil
  var identifier: String? = nil
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      if let label {
        HStack(spacing: Space.sm) {
          Icon(icon, size: 24)
          Text(label).appFont(.bodyMedium)
        }
        .padding(.horizontal, Space.xs)
      } else {
        Icon(icon, size: 24).frame(width: 32, height: 32)
      }
    }
    .glassButton(prominent: true)
    .controlSize(.large)
    .buttonBorderShape(label == nil ? ButtonBorderShape.circle : ButtonBorderShape.capsule)
    .accessibilityLabel(Text(accessibilityLabel ?? label ?? ""))
    .accessibilityIdentifier(identifier ?? "")
  }
}

/// `Forum.PhotoLabel` over a photo: 12 medium on glass darkened with `forum_photo_scrim`
/// (white text), or tinted `primary` when `prominent` (the PlantVision label). Before
/// iOS 26 the scrim itself is the fill.
struct PhotoChip: View {
  let text: String
  var icon: String? = nil
  var prominent: Bool = false

  init(_ text: String, icon: String? = nil, prominent: Bool = false) {
    self.text = text
    self.icon = icon
    self.prominent = prominent
  }

  var body: some View {
    label
      .padding(.leading, Space.sm).padding(.trailing, 10).padding(.vertical, Space.xs)
      .modifier(PhotoChipGlass(fill: prominent ? tone("primary") : tone("forum_photo_scrim")))
  }

  private var label: some View {
    HStack(spacing: 5) {
      if let icon { Icon(icon, size: 14) }
      Text(text).appFont(size: TextSize.caption, weight: .medium).lineLimit(1)
    }
    .foregroundStyle(prominent ? tone("on_primary") : tone("forum_on_photo"))
  }
}

private struct PhotoChipGlass: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  let fill: Color
  func body(content: Content) -> some View {
    if opaque {
      content.background(fill, in: Capsule()).background(Color.black, in: Capsule())
    } else if #available(iOS 26.0, *) {
      content.glassEffect(Glass.regular.tint(fill), in: .capsule)
    } else {
      content.background(fill, in: Capsule())
    }
  }
}

/// The bottom message of `.snackbar(_:)`: on glass (a floating control), 14 medium in
/// ink, read out by VoiceOver when it appears.
private struct SnackbarModifier: ViewModifier {
  @Binding var message: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let seconds: Double

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottom) {
        if let text = message {
          Text(text)
            .appFont(.bodyMedium).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.lg).padding(.vertical, 14)
            .glass(corner: Radius.md, interactive: true)
            .padding(.horizontal, Space.lg).padding(.bottom, Space.sm)
            .onTapGesture { message = nil }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("snackbar")
            .task(id: text) {
              UIAccessibility.post(notification: .announcement, argument: text)
              try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
              if !Task.isCancelled, message == text { message = nil }
            }
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: message)
  }
}

/// The app alert cannot present through a sheet. The frontmost editor owns messages
/// until it closes, including failed writes where the editor must stay open.
private struct SheetMessages: ViewModifier {
  @EnvironmentObject private var s: Store
  @State private var id = UUID()

  func body(content: Content) -> some View {
    content
      .onAppear {
        if !s.messageHosts.contains(id) { s.messageHosts.append(id) }
      }
      .onDisappear { s.messageHosts.removeAll { $0 == id } }
      .alert(
        s.r("app_name"),
        isPresented: Binding(
          get: { s.messageHosts.last == id && s.message != nil },
          set: { if !$0 && s.messageHosts.last == id { s.message = nil } })
      ) {
        Button("OK") { s.message = nil }
      } message: {
        Text(s.message ?? "")
      }
  }
}

extension View {
  func sheetMessages() -> some View { modifier(SheetMessages()) }
}
