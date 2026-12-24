import SwiftUI

// Rows, section headers, states and photos, as Android draws them (item_profile_link_row,
// SectionUiKit, the empty states, OfflineNoticeView, the shimmer, the avatars). Opaque
// content; see the catalogue in Design.swift.

/// A section title inside a page: 16 bold in ink (the Home and Garden section titles),
/// an optional regular caption under it, and an optional action on the right in `primary`
/// (Home's "See all").
struct SectionHeader: View {
  let title: String
  var caption: String? = nil
  var action: String? = nil
  var run: (() -> Void)? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(title).appFont(size: TextSize.titleSmall, weight: .bold).foregroundStyle(ink)
          .accessibilityAddTraits(.isHeader)
        if let caption { Text(caption).appFont(.captionRegular).foregroundStyle(ink) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let action, let run {
        Button(action: run) {
          Text(action).appFont(.caption).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            .foregroundStyle(tone("primary"))
        }
        .buttonStyle(.plain)
      }
    }
  }
}

/// `item_profile_link_row`: a card (`App.GlassCard`, at least 64 high) with a 32pt
/// `primary` icon, the title (`TextAppearance.App.Title`), an optional 13pt subtitle and a
/// chevron. Put it in a `NavigationLink` or `Button` label with `.buttonStyle(.plain)`.
struct LinkRow: View {
  let icon: String
  let title: String
  var subtitle: String? = nil
  var iconTint: Color = leaf

  var body: some View {
    HStack(spacing: Space.md) {
      Icon(icon, size: 32).foregroundStyle(iconTint)
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(title).appFont(.title).foregroundStyle(ink)
        if let subtitle { Text(subtitle).appFont(.bodySmall).foregroundStyle(ink) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Icon("ic_chevron_right", size: 24).foregroundStyle(mutedInk)
    }
    .frame(minHeight: 32)
    .surfaceCard()
    .contentShape(Rectangle())
  }
}

/// `SectionUiKit.sectionRow`: the row of a collapsible section body. A 34pt icon circle
/// (or a photo in its place), a 14 medium title, an optional 12 subtitle, optional
/// trailing text, and a chevron when it opens something.
struct SectionRow: View {
  let icon: String
  let title: String
  var subtitle: String? = nil
  var trailing: String? = nil
  var trailingTint: Color = ink
  var iconTint: Color = leaf
  var photo: Image? = nil
  var chevron: Bool = false

  var body: some View {
    HStack(spacing: Space.md) {
      if let photo {
        photo.resizable().scaledToFill().frame(width: 34, height: 34).clipShape(Circle())
          .accessibilityHidden(true)
      } else {
        IconBadge(icon: icon, size: 34, iconSize: 20, tint: iconTint)
      }
      VStack(alignment: .leading, spacing: 0) {
        Text(title).appFont(.bodyMedium).foregroundStyle(ink)
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle).appFont(.caption).foregroundStyle(ink)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let trailing, !trailing.isEmpty {
        Text(trailing).appFont(.bodySmall).foregroundStyle(trailingTint)
      }
      if chevron {
        Icon("ic_chevron_right", size: 20).foregroundStyle(mutedInk)
      }
    }
    .padding(.vertical, 10)
    .contentShape(Rectangle())
  }
}

/// `SectionUiKit.factRow`: a 32pt icon circle, the label (13) and the value (14 medium).
/// The value sits on the label's line when both fit, otherwise under it.
struct FactRow: View {
  let icon: String
  let label: String
  let value: String

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      IconBadge(icon: icon, size: 32, iconSize: 18)
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: Space.md) {
          labelText.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          valueText.fixedSize()
        }
        VStack(alignment: .leading, spacing: 3) {
          labelText.lineLimit(2)
          valueText
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.vertical, 7)
  }

  private var labelText: some View {
    Text(label).appFont(.bodySmall).foregroundStyle(ink)
  }

  private var valueText: some View {
    Text(value).appFont(.bodyMedium).foregroundStyle(ink)
  }
}

/// `SectionUiKit.bulletRow`: a 7pt coloured dot, then wrapping 14 text.
struct BulletRow: View {
  let text: String
  var dot: Color = leaf

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Circle().fill(dot).frame(width: 7, height: 7).padding(.top, 6).accessibilityHidden(true)
      Text(text).appFont(.body).foregroundStyle(ink).lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 6)
  }
}

/// A card whose header stays while its body opens and closes
/// (`ExpandableSectionAnimator`): optional icon badge, title, optional subtitle, and a
/// chevron that turns over in 0.3 s.
struct ExpandableSection<Content: View>: View {
  let title: String
  var icon: String? = nil
  var subtitle: String? = nil
  @Binding var expanded: Bool
  let content: Content

  init(
    _ title: String, icon: String? = nil, subtitle: String? = nil, expanded: Binding<Bool>,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.icon = icon
    self.subtitle = subtitle
    _expanded = expanded
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeOut(duration: 0.3)) { expanded.toggle() }
      } label: {
        HStack(spacing: Space.md) {
          if let icon { IconBadge(icon: icon, size: 34, iconSize: 20) }
          VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title).appFont(.title).foregroundStyle(ink)
            if let subtitle { Text(subtitle).appFont(.bodySmall).foregroundStyle(ink) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Icon("ic_chevron_down", size: 24).foregroundStyle(mutedInk)
            .rotationEffect(.degrees(expanded ? 180 : 0))
        }
        .padding(Space.lg)
        .contentShape(RoundedRectangle(cornerRadius: Radius.sectionHeader, style: .continuous))
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(expanded ? [.isHeader, .isSelected] : .isHeader)
      if expanded {
        VStack(alignment: .leading, spacing: 0) { content }
          .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
          .transition(.opacity)
      }
    }
    .surfaceCard(padding: 0)
  }
}

/// A task row with a round check (care tasks, checklists): `primary` filled with a white
/// tick when done, a `card_stroke` ring when not. The whole row toggles.
struct ChecklistRow: View {
  let text: String
  var detail: String? = nil
  let done: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(alignment: .center, spacing: Space.md) {
        ZStack {
          if done {
            Circle().fill(tone("primary"))
            Icon("ic_check", size: 16).foregroundStyle(tone("on_primary"))
          } else {
            Circle().strokeBorder(tone("card_stroke"), lineWidth: Stroke.focus)
          }
        }
        .frame(width: 24, height: 24)
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(text).appFont(.body).foregroundStyle(ink)
          if let detail { Text(detail).appFont(.caption).foregroundStyle(ink) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, Space.sm)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(done ? .isSelected : [])
  }
}

/// `bg_care_plan_metric_chip`: an outlined chip (`card_stroke`, 12 corners) with a
/// `primary` icon, a value and an optional label.
struct MetricChip: View {
  let icon: String
  let value: String
  var label: String? = nil

  var body: some View {
    HStack(spacing: Space.sm) {
      Icon(icon, size: 18).foregroundStyle(tone("primary"))
      VStack(alignment: .leading, spacing: 0) {
        if let label { Text(label).appFont(.caption).foregroundStyle(ink) }
        Text(value).appFont(.bodyMedium).foregroundStyle(ink)
      }
    }
    .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
    .overlay(
      RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
  }
}

/// `Profile.StatTile`: a `surface_variant` pill (`bg_stat_pill`, 16 corners) with a 22
/// medium number in its colour and a 13 label.
struct StatTile: View {
  let value: String
  let label: String
  var valueTint: Color = leaf

  var body: some View {
    HStack(spacing: Space.md) {
      Text(value).appFont(size: 22, weight: .medium).foregroundStyle(valueTint)
        .frame(minWidth: 36)
      Text(label).appFont(.bodySmall).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Space.md).padding(.vertical, 10)
    .background(tone("surface_variant"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
  }
}

/// Android's empty state (`fragment_garden`'s `garden_empty_state`, Profile's): a 220pt
/// illustration (`illustration_empty_garden`, `_scans`, `_reminders`) or an 80pt
/// `primary_variant` icon, the title in `Headline`, the text centred, a filled button and
/// an optional text button under it.
struct EmptyState: View {
  var illustration: String? = nil
  var icon: String? = nil
  let title: String
  let text: String
  var action: String? = nil
  var actionIcon: String? = nil
  var actionIdentifier: String? = nil
  var run: (() -> Void)? = nil
  var secondary: String? = nil
  var secondaryIcon: String? = nil
  var runSecondary: (() -> Void)? = nil

  var body: some View {
    VStack(spacing: 0) {
      if let illustration {
        Image(illustration).resizable().scaledToFit().frame(width: 220, height: 220)
          .accessibilityHidden(true)
      } else if let icon {
        Icon(icon, size: 80).foregroundStyle(tone("primary_variant"))
      }
      Text(title).appFont(.headline).foregroundStyle(ink).multilineTextAlignment(.center)
        .padding(.top, illustration == nil ? Space.lg : Space.xs)
      Text(text).appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
        .padding(.top, Space.sm)
      if let action, let run {
        Button(action: run) { ButtonLabel(action, icon: actionIcon) }
          .appButton(.filled)
          .accessibilityIdentifier(actionIdentifier ?? "")
          .padding(.top, Space.xl)
      }
      if let secondary, let runSecondary {
        Button(action: runSecondary) { ButtonLabel(secondary, icon: secondaryIcon) }
          .appButton(.text)
          .padding(.top, Space.sm)
      }
    }
    .padding(.horizontal, Space.xl2)
    .frame(maxWidth: .infinity)
  }
}

/// `OfflineNoticeView`: the slim amber strip of a screen that needs the server, shown
/// while the phone is offline. `warning_amber` 13 medium text and `ic_offline` on
/// `warning_amber_bg`, full width. Default text: `offline_notice_needs_connection`.
struct OfflineNotice: View {
  @EnvironmentObject private var s: Store
  var text: String? = nil

  var body: some View {
    HStack(spacing: Space.sm) {
      Icon("ic_offline", size: 20).foregroundStyle(tone("warning_amber"))
      Text(text ?? s.r("offline_notice_needs_connection"))
        .appFont(size: TextSize.bodySmall, weight: .medium)
        .foregroundStyle(tone("warning_amber"))
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Space.gutter).padding(.vertical, Space.sm)
    .background(tone("warning_amber_bg"))
    .accessibilityElement(children: .combine)
  }
}

/// A failed load inside a page: `ic_error` in `disease_red` on the `disease_red_bg` panel,
/// the message in ink and a `retry` button when there is something to retry.
struct ErrorNotice: View {
  @EnvironmentObject private var s: Store
  let text: String
  var retry: (() -> Void)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.md) {
        Icon("ic_error", size: 24).foregroundStyle(tone("disease_red"))
        Text(text).appFont(.body).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let retry {
        Button(action: retry) { Text(s.r("retry")) }.appButton(.outlined)
          .accessibilityIdentifier("retry")
      }
    }
    .statusPanel(.disease)
  }
}

/// The loading placeholder (Android's `ShimmerFrameLayout`): a `shimmer_base` block with a
/// `shimmer_highlight` sweep, in the shape of what it stands for.
struct ShimmerBlock: View {
  var corner: CGFloat = Radius.lg
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var phase: CGFloat = 0

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
    shape.fill(tone("shimmer_base"))
      .overlay(
        GeometryReader { geo in
          LinearGradient(
            colors: [tone("shimmer_base"), tone("shimmer_highlight"), tone("shimmer_base")],
            startPoint: .leading, endPoint: .trailing
          )
          .frame(width: geo.size.width * 0.6)
          .offset(x: -geo.size.width * 0.6 + phase * geo.size.width * 1.6)
        }
      )
      .clipShape(shape)
      .frame(maxWidth: .infinity)
      .onChange(of: reduceMotion, initial: true) { _, reduced in
        if reduced {
          phase = 0
          return
        }
        withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 }
      }
      .accessibilityHidden(true)
  }
}

/// The plant placeholder of a photo that is missing or loading: `ic_plant_placeholder`
/// in `primary` on `icon_bg`.
struct PhotoPlaceholder: View {
  var body: some View {
    ZStack {
      tone("icon_bg")
      Icon("ic_plant_placeholder", size: 32).foregroundStyle(leaf)
    }
  }
}

/// A photo shipped in the app bundle as a loose file (the class photos of the guide).
/// SwiftUI's `Image(_:)` looks only in asset catalogs, so the file is read through UIKit.
struct BundledPhoto: View {
  let name: String
  var body: some View {
    if let photo = UIImage(named: name) {
      Image(uiImage: photo).resizable()
    } else {
      PhotoPlaceholder()
    }
  }
}

/// A photo from the network with the plant placeholder while it loads or when it fails.
struct RemotePhoto: View {
  let url: URL?
  var corner: CGFloat = Radius.md
  var body: some View {
    AsyncImage(url: url) { phase in
      if let image = phase.image {
        image.filledPhoto()
      } else {
        PhotoPlaceholder()
      }
    }.clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
  }
}

/// A member's avatar (`Forum.Avatar`, `ShapeAppearance.App.Avatar`): the monogram in white
/// on `primary`, the photo over it when there is one. Without a name it is the profile
/// placeholder: Android's `ic_avatar_placeholder` is `ic_profile` inset by a quarter on each
/// side, so the icon fills the middle half of the circle, in `primary` on `icon_bg`.
struct Avatar: View {
  var name: String? = nil
  var url: URL? = nil
  var size: CGFloat = 32

  var body: some View {
    ZStack {
      if let name, let first = name.trimmingCharacters(in: .whitespaces).first {
        Circle().fill(tone("primary"))
        Text(String(first).uppercased())
          .appFont(size: max(12, size * 0.38), weight: .medium)
          .foregroundStyle(tone("forum_on_photo"))
      } else {
        Circle().fill(tone("icon_bg"))
        Icon("ic_profile", size: size * 0.5).foregroundStyle(leaf)
      }
      if let url {
        AsyncImage(url: url) { phase in
          if let image = phase.image { image.filledPhoto() } else { Color.clear }
        }
        .clipShape(Circle())
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
