import SwiftUI

/// Loaded species answers, kept for the life of the process so a card and the page behind it
/// do not ask twice.
@MainActor
enum SpeciesCache {
  static var info = [String: SpeciesInfo]()
  static var profile = [String: SpeciesProfile]()
  static func key(_ name: String, _ locale: String) -> String { locale + ":" + name.lowercased() }
}

/// Android's `SpeciesInfoCardView` (`view_species_info_card.xml`), the one reusable species
/// card: the Wikipedia photo, the name with the attribution "i", the scientific name, the
/// description folded to four lines and "More about this species", which opens
/// `SpeciesDetail`. Other screens embed this card, never their own species block.
struct SpeciesInfoCard: View {
  @EnvironmentObject var s: Store
  let name: String
  var common: String? = nil
  @State private var info: SpeciesInfo?
  @State private var expanded = false
  @State private var attribution = false

  init(name: String, common: String? = nil) {
    self.name = name
    self.common = common
  }

  private var scientific: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var commonName: String? {
    let clean = common?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return clean.isEmpty ? nil : clean
  }

  /// A Russian reader gets the Russian Wikipedia title when the common name is not Russian.
  private var displayName: String {
    let localized = info?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = localized?.isEmpty == false ? localized : nil
    if s.russian && !SpeciesNames.hasCyrillic(commonName) {
      return title ?? commonName ?? scientific
    }
    return commonName ?? title ?? scientific
  }

  private var extract: String? {
    guard let info, let value = SpeciesFacts.extract(info) else { return nil }
    switch value {
    case .plain(let text): return text
    case .genus(let text, let title):
      let note = title.map { s.r("species_info_genus_note", $0) } ?? s.r("species_info_genus_note_plain")
      return note + "\n\n" + text
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let url = info?.photos.first {
        RemotePhoto(url: url, corner: Radius.md)
          .frame(height: 160).frame(maxWidth: .infinity)
          .clipped()
          .padding(.bottom, Space.md)
          .accessibilityHidden(true)
      }
      HStack(alignment: .center, spacing: Space.xs) {
        Text(displayName).appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
        if info != nil {
          Button {
            attribution = true
          } label: {
            Icon("ic_info_outline", size: 20).foregroundStyle(mutedInk).frame(width: 40, height: 40)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(s.r("wikipedia_attribution_title")))
        }
      }
      if scientific.lowercased() != displayName.lowercased() {
        Text(scientific).appFont(.bodySmall).italic().foregroundStyle(ink)
      }
      if let extract {
        Text(extract).appFont(.body).foregroundStyle(ink)
          .lineLimit(expanded ? nil : 4)
          .padding(.top, Space.sm)
        Button {
          withAnimation(.easeOut(duration: 0.25)) { expanded.toggle() }
        } label: {
          HStack(spacing: Space.xs) {
            Text(expanded ? s.r("species_info_collapse") : s.r("species_info_expand"))
              .appFont(.bodyMedium)
            Icon(expanded ? "ic_chevron_up" : "ic_chevron_down", size: 18)
          }
          .foregroundStyle(tone("primary"))
          .frame(minHeight: 40)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
          Text(
            s.r(
              "species_info_toggle_content_description", displayName,
              expanded ? s.r("species_info_collapse") : s.r("species_info_expand"))))
      }
      NavigationLink {
        SpeciesDetail(name: scientific, common: commonName)
      } label: {
        Text(s.r("species_info_more")).appFont(.bodyMedium).foregroundStyle(tone("primary"))
          .frame(minHeight: 40)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("speciesMore")
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      tone("surface_container_low"),
      in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("speciesCard")
    .wikipediaAttribution(info, isPresented: $attribution)
    .task(id: name + s.locale) { await load() }
  }

  private func load() async {
    let key = SpeciesCache.key(scientific, s.locale)
    if let cached = SpeciesCache.info[key] {
      info = cached
      return
    }
    guard !s.demo else { return }
    if let reply: SpeciesInfo = try? await API.fetch(
      ScanRequests.speciesInfo(scientific, locale: s.locale)), reply.hasContent
    {
      SpeciesCache.info[key] = reply
      info = reply
    }
  }
}

/// Small text checks for species names.
enum SpeciesNames {
  static func hasCyrillic(_ text: String?) -> Bool {
    guard let text else { return false }
    return text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
  }
}

extension View {
  /// Android's `WikipediaAttribution` dialog: source, licence and photo credit of the
  /// Wikipedia text and photo, with the licence and the article one tap away.
  func wikipediaAttribution(_ info: SpeciesInfo?, isPresented: Binding<Bool>) -> some View {
    modifier(SpeciesAttribution(info: info, isPresented: isPresented))
  }
}

struct SpeciesAttribution: ViewModifier {
  @EnvironmentObject var s: Store
  @Environment(\.openURL) private var openURL
  let info: SpeciesInfo?
  @Binding var isPresented: Bool

  func body(content: Content) -> some View {
    content.alert(s.r("wikipedia_attribution_title"), isPresented: $isPresented) {
      Button(s.r("wikipedia_attribution_close"), role: .cancel) {}
      Button(s.r("wikipedia_attribution_licence")) {
        if let url = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/") { openURL(url) }
      }
      if let page = info?.page_url?.trimmingCharacters(in: .whitespacesAndNewlines),
        page.hasPrefix("https://"), let url = URL(string: page)
      {
        Button(s.r("identify_wikipedia")) { openURL(url) }
      }
    } message: {
      Text(message)
    }
  }

  private var message: String {
    var parts = [String]()
    let title = info?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    parts.append(
      title.isEmpty
        ? s.r("wikipedia_attribution_body") : s.r("wikipedia_attribution_body_article", title))
    parts.append(s.r("wikipedia_attribution_photos"))
    let credit = info?.image_credit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !credit.isEmpty {
      let licence = info?.image_license?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      parts.append(
        licence.isEmpty
          ? s.r("wikipedia_attribution_photo_credit", credit)
          : s.r("wikipedia_attribution_photo_credit_licence", credit, licence))
    }
    if info?.translated == true { parts.append(s.r("wikipedia_attribution_translated")) }
    return parts.joined(separator: "\n\n")
  }
}
