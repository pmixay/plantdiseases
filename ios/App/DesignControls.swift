import SwiftUI

// Content controls: Android's buttons, chips, pills and inputs, opaque and in Android's
// colours. Floating controls (glass) are in Design.swift; see its catalogue.

/// The Material button styles of values/themes.xml.
enum AppButtonKind {
  /// `App.Button.Filled`: `primary` fill, `on_primary` label. The main action in content.
  case filled
  /// `Widget.Material3.Button.TonalButton`: `primary_light` fill, ink label.
  case tonal
  /// `Widget.Material3.Button.OutlinedButton`: `card_stroke` outline, `primary` label.
  case outlined
  /// `Widget.Material3.Button.TextButton`: no fill, `primary` label.
  case text
  /// `App.Button.DangerOutlined`: `disease_red` outline and label, 52 high.
  case dangerOutlined
  /// `App.Button.DangerFilled`: `danger_button` fill, `on_danger_button` label, 52 high.
  case dangerFilled
}

/// Android's button shape (24 corners), height (48, or 52 for the danger pair), padding
/// (`space_2xl`) and label (14 medium). Disabled buttons keep their label contrast.
struct AppButtonStyle: ButtonStyle {
  var kind: AppButtonKind = .filled
  var fullWidth: Bool = false
  @Environment(\.isEnabled) private var enabled: Bool

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: Radius.button, style: .continuous)
    return configuration.label
      .appFont(.bodyMedium)
      .fixedSize(horizontal: false, vertical: true)
      .multilineTextAlignment(.center)
      .foregroundStyle(label)
      .padding(.horizontal, kind == .text ? Space.md : Space.xl2)
      .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
      .background(fill.opacity(configuration.isPressed ? 0.82 : 1), in: shape)
      .overlay(shape.strokeBorder(stroke, lineWidth: Stroke.hairline))
      .contentShape(shape)
  }

  private var height: CGFloat {
    switch kind {
    case .dangerOutlined, .dangerFilled: return 52
    case .text: return 44
    default: return 48
    }
  }

  private var label: Color {
    guard enabled else { return ink }
    switch kind {
    case .filled: return tone("on_primary")
    case .tonal: return ink
    case .outlined, .text: return tone("primary")
    case .dangerOutlined: return tone("disease_red")
    case .dangerFilled: return tone("on_danger_button")
    }
  }

  private var fill: Color {
    switch kind {
    case .filled: return enabled ? tone("primary") : tone("surface_container_highest")
    case .tonal: return enabled ? tone("primary_light") : tone("surface_container_highest")
    case .dangerFilled: return enabled ? tone("danger_button") : tone("surface_container_highest")
    case .outlined, .text, .dangerOutlined: return Color.clear
    }
  }

  private var stroke: Color {
    switch kind {
    case .outlined: return tone("card_stroke")
    case .dangerOutlined: return enabled ? tone("disease_red") : tone("card_stroke")
    default: return Color.clear
    }
  }
}

extension View {
  /// An Android button in the flow of a page, card, form or sheet (opaque, not glass).
  func appButton(_ kind: AppButtonKind = .filled, fullWidth: Bool = false) -> some View {
    buttonStyle(AppButtonStyle(kind: kind, fullWidth: fullWidth))
  }
}

/// A button label with Android's leading icon (`app:icon`, 18pt, 8pt from the text).
struct ButtonLabel: View {
  let text: String
  var icon: String? = nil

  init(_ text: String, icon: String? = nil) {
    self.text = text
    self.icon = icon
  }

  var body: some View {
    HStack(spacing: Space.sm) {
      if let icon { Icon(icon, size: 18) }
      Text(text)
    }
  }
}

/// A small status label in a pill (`Forum.Pill`): 12 medium in the status colour on its
/// `_bg` fill, an optional Android icon before it.
struct StatusPill: View {
  let text: String
  var icon: String? = nil
  var status: StatusTone = .plain

  init(_ text: String, icon: String? = nil, status: StatusTone = .plain) {
    self.text = text
    self.icon = icon
    self.status = status
  }

  var body: some View {
    HStack(spacing: Space.xs) {
      if let icon { Icon(icon, size: 14) }
      Text(text).appFont(size: TextSize.caption, weight: .medium).lineLimit(1)
    }
    .foregroundStyle(status == .plain ? ink : status.strong)
    .padding(.leading, Space.sm).padding(.trailing, icon == nil ? Space.sm : 10)
    .padding(.vertical, 3)
    .background(status.fill, in: Capsule())
  }
}

/// The red count on an icon (the Home bell's `tv_notifications_badge`): white 9pt medium
/// on `disease_red`, at least 16 across.
struct CountBadge: View {
  let count: Int
  var body: some View {
    Text(count > 99 ? "99+" : "\(count)")
      .appFont(.caption)
      .foregroundStyle(Color.white)
      .padding(.horizontal, 3)
      .frame(minWidth: 16, minHeight: 16)
      .background(tone("disease_red"), in: Capsule())
      .accessibilityHidden(true)
  }
}

/// `Widget.Material3.Chip.Filter`: 32 high, 8 corners; `primary_light` with a check when
/// selected, `surface` with the `card_stroke` outline when not (`chip_bg_color`,
/// `forum_chip_text`).
struct FilterChip: View {
  let text: String
  let selected: Bool
  var icon: String? = nil
  /// `app:checkedIconEnabled`: false where Android's chip only changes colour when chosen.
  var check = true
  let action: () -> Void

  init(
    _ text: String, selected: Bool, icon: String? = nil, check: Bool = true,
    action: @escaping () -> Void
  ) {
    self.text = text
    self.selected = selected
    self.icon = icon
    self.check = check
    self.action = action
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
    Button(action: action) {
      HStack(spacing: Space.sm) {
        if selected && check {
          Icon("ic_check", size: 18)
        } else if let icon {
          Icon(icon, size: 18)
        }
        Text(text).appFont(.bodyMedium)
      }
      .foregroundStyle(selected ? tone("primary") : ink)
      .padding(.horizontal, Space.md)
      .frame(minWidth: 44, minHeight: 44)
      .background(selected ? tone("primary_light") : tone("surface"), in: shape)
      .overlay(shape.strokeBorder(selected ? Color.clear : tone("card_stroke"), lineWidth: Stroke.hairline))
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// `Widget.Material3.Chip.Assist` / suggestion chip: an outlined 32-high chip with an
/// optional `primary` icon and the label in ink.
struct AssistChip: View {
  let text: String
  var icon: String? = nil
  let action: () -> Void

  init(_ text: String, icon: String? = nil, action: @escaping () -> Void) {
    self.text = text
    self.icon = icon
    self.action = action
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
    Button(action: action) {
      HStack(spacing: Space.sm) {
        if let icon { Icon(icon, size: 18).foregroundStyle(tone("primary")) }
        Text(text).appFont(.bodyMedium).foregroundStyle(ink)
      }
      .padding(.horizontal, Space.md)
      .frame(minWidth: 44, minHeight: 44)
      .background(tone("surface"), in: shape)
      .overlay(shape.strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
      .contentShape(shape)
    }
    .buttonStyle(.plain)
  }
}

/// `App.TextInputLayout.Outlined`: a 56-high outlined field with `radius_md` corners, the
/// label on its top edge, `primary` outline while focused, the error text in `disease_red`
/// under it (and the outline red), otherwise the helper text, and a counter when `limit`
/// is set (input past the limit is cut). `surface` is the colour behind the field, so the
/// label's cut-out matches it.
struct OutlinedField: View {
  let label: String
  @Binding var text: String
  var error: String? = nil
  var helper: String? = nil
  var limit: Int? = nil
  var multiline: Bool = false
  var surface: Color = tone("background")
  var identifier: String? = nil
  @Environment(\.dynamicTypeSize) private var typeSize
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      if typeSize.isAccessibilitySize {
        Text(label).appFont(.caption).foregroundStyle(labelInk).accessibilityHidden(true)
      }
      input
        .appFont(.body)
        .foregroundStyle(ink)
        .focused($focused)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier ?? "")
        .padding(.horizontal, Space.lg).padding(.vertical, 14)
        .frame(minHeight: 56, alignment: .leading)
        .overlay(
          RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder(outline, lineWidth: focused || error != nil ? Stroke.focus : Stroke.hairline)
        )
        .overlay(alignment: .topLeading) {
          if !typeSize.isAccessibilitySize {
            Text(label).appFont(.caption).foregroundStyle(labelInk)
              .padding(.horizontal, Space.xs).background(surface)
              .offset(x: Space.md, y: -8)
              .accessibilityHidden(true)
          }
        }
        .padding(.top, 8)
      footer
    }
    .onChange(of: text) { _, new in
      if let limit, new.count > limit { text = String(new.prefix(limit)) }
    }
  }

  @ViewBuilder private var input: some View {
    if multiline {
      TextField("", text: $text, axis: .vertical).lineLimit(3...10)
    } else {
      TextField("", text: $text)
    }
  }

  @ViewBuilder private var footer: some View {
    if error != nil || helper != nil || limit != nil {
      HStack(alignment: .top) {
        if let error {
          Text(error).appFont(.caption).foregroundStyle(tone("disease_red"))
        } else if let helper {
          Text(helper).appFont(.caption).foregroundStyle(ink)
        }
        Spacer(minLength: Space.sm)
        if let limit {
          Text("\(text.count)/\(limit)").appFont(.caption).foregroundStyle(ink)
        }
      }
      .padding(.horizontal, Space.lg)
    }
  }

  private var outline: Color {
    if error != nil { return tone("disease_red") }
    return focused ? tone("primary") : tone("card_stroke")
  }

  private var labelInk: Color {
    if error != nil { return tone("disease_red") }
    return focused ? tone("primary") : ink
  }
}

/// The search field of the Community and Garden headers (`bg_forum_search`): a
/// `surface_container` capsule with `ic_search`, the prompt in ink and a clear button.
struct SearchField: View {
  @EnvironmentObject private var s: Store
  @Binding var text: String
  let prompt: String
  var identifier: String = "search"

  var body: some View {
    HStack(spacing: Space.sm) {
      Icon("ic_search", size: 20).foregroundStyle(mutedInk)
      TextField("", text: $text, prompt: Text(prompt).foregroundStyle(ink))
        .appFont(.body).foregroundStyle(ink)
        .submitLabel(.search)
        .accessibilityLabel(Text(prompt))
        .accessibilityIdentifier(identifier)
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Icon("ic_close", size: 18).foregroundStyle(mutedInk)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(s.r("close")))
      }
    }
    .padding(.horizontal, Space.lg)
    .frame(minHeight: 44)
    .background(tone("surface_container"), in: Capsule())
  }
}

/// The look of a segmented choice.
enum SegmentLook {
  /// `bg_segmented_container` + `bg_segment_active`: a `surface_variant` track with the
  /// chosen segment filled `primary` (the Profile language switch).
  case segmented
  /// `bg_pill_track` + `bg_pill_segment`: a `surface_container` capsule track with the
  /// chosen pill in `primary_light` outlined `primary` (plan tabs, billing period).
  case pill
}

/// A row of mutually exclusive choices drawn as Android draws them. `icon` names an
/// Android drawable shown before a label (the flags of the language switch).
struct SegmentedChoice<Value: Hashable>: View {
  let options: [Value]
  @Binding var selection: Value
  let label: (Value) -> String
  var icon: ((Value) -> String?)? = nil
  var look: SegmentLook = .segmented

  var body: some View {
    AdaptiveRow(spacing: 0) {
      ForEach(options, id: \.self) { option in
        segment(option)
      }
    }
    .padding(3)
    .background(track)
  }

  private func segment(_ option: Value) -> some View {
    let chosen = option == selection
    return Button {
      selection = option
    } label: {
      HStack(spacing: Space.sm) {
        if let name = icon?(option) { Icon(name, size: 20) }
        Text(label(option)).appFont(.bodyMedium)
      }
      .foregroundStyle(chosen && look == .segmented ? tone("on_primary") : ink)
      .frame(maxWidth: .infinity, minHeight: 44)
      .background(chosenFill(chosen))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }

  @ViewBuilder private func chosenFill(_ chosen: Bool) -> some View {
    if chosen {
      switch look {
      case .segmented:
        RoundedRectangle(cornerRadius: 13, style: .continuous).fill(tone("primary"))
      case .pill:
        Capsule().fill(tone("primary_light"))
          .overlay(Capsule().strokeBorder(tone("primary"), lineWidth: Stroke.selected))
      }
    } else {
      Color.clear
    }
  }

  @ViewBuilder private var track: some View {
    switch look {
    case .segmented:
      RoundedRectangle(cornerRadius: Radius.md, style: .continuous).fill(tone("surface_variant"))
    case .pill:
      Capsule().fill(tone("surface_container"))
        .overlay(Capsule().strokeBorder(tone("divider"), lineWidth: Stroke.hairline))
    }
  }
}

/// A settings row with a switch (`fragment_profile`'s switch rows): the title in
/// `TextAppearance.App.Title`, the subtitle at 13 in ink, the switch in `primary`.
struct ToggleRow: View {
  let title: String
  var subtitle: String? = nil
  @Binding var isOn: Bool
  var identifier: String? = nil

  var body: some View {
    HStack(spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(title).appFont(.title).foregroundStyle(ink)
        if let subtitle { Text(subtitle).appFont(.bodySmall).foregroundStyle(ink) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Toggle(title, isOn: $isOn).labelsHidden().tint(tone("primary"))
        .accessibilityIdentifier(identifier ?? "")
    }
    .padding(.vertical, Space.md)
  }
}

/// A row with a number and minus and plus buttons in Android's outlined round buttons.
/// `text` formats the value for the row (with its unit).
struct StepperRow: View {
  let title: String
  @Binding var value: Int
  let range: ClosedRange<Int>
  var step: Int = 1
  let text: (Int) -> String

  var body: some View {
    AdaptiveRow(spacing: Space.md) {
      Text(title).appFont(.title).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
      round(symbol: "minus", enabled: value - step >= range.lowerBound) { value -= step }
      Text(text(value)).appFont(.bodyMedium).foregroundStyle(ink).monospacedDigit()
        .frame(minWidth: 44)
      round(symbol: "plus", enabled: value + step <= range.upperBound) { value += step }
    }
    .padding(.vertical, Space.sm)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(title))
    .accessibilityValue(Text(text(value)))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: if value + step <= range.upperBound { value += step }
      case .decrement: if value - step >= range.lowerBound { value -= step }
      @unknown default: break
      }
    }
  }

  private func round(symbol: String, enabled: Bool, run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
        .foregroundStyle(enabled ? tone("primary") : tone("guest_locked"))
        .frame(width: 44, height: 44)
        .overlay(Circle().strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
  }
}

/// Android's `ChipGroup`: chips in rows that wrap onto the next line, `space_sm` apart
/// both ways.
struct ChipFlow: Layout {
  var spacing: CGFloat = Space.sm
  var lineSpacing: CGFloat = Space.sm

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: proposal.width ?? width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for index in row.items {
        let size = measure(subviews[index], width: bounds.width)
        subviews[index].place(
          at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += row.height + lineSpacing
    }
  }

  private func measure(_ item: LayoutSubview, width: CGFloat) -> CGSize {
    let ideal = item.sizeThatFits(.unspecified)
    guard ideal.width > width else { return ideal }
    return item.sizeThatFits(ProposedViewSize(width: width, height: nil))
  }

  private struct Row {
    var items = [Int]()
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows = [Row]()
    var current = Row()
    for index in subviews.indices {
      let size = measure(subviews[index], width: width)
      let next = current.items.isEmpty ? size.width : current.width + spacing + size.width
      if !current.items.isEmpty && next > width {
        rows.append(current)
        current = Row()
      }
      current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
      current.height = max(current.height, size.height)
      current.items.append(index)
    }
    if !current.items.isEmpty { rows.append(current) }
    return rows
  }
}
