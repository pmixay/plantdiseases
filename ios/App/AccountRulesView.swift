import SwiftUI

/// The community rules (`PrivacyPolicyActivity.communityRulesIntent`): the bundled
/// `community_rules.html`, the same file the Android app shows, as native text.
struct CommunityRulesView: View {
  var body: some View { LegalPage(document: .rules) }
}

/// The privacy policy (`PrivacyPolicyActivity`): Android's bundled `privacy_policy.html` as
/// native text. It is the Android app's disclosure, so it describes the Android build.
struct PrivacyPolicyView: View {
  init() {}
  var body: some View { LegalPage(document: .privacy) }
}

/// Android's legal page (`activity_privacy_policy.xml`): the RU and EN chips switch the
/// page's language only (it opens in the app's), then the document's blocks: the title in
/// Headline, the date, headings, paragraphs and bullets. Mail and web links leave the app.
struct LegalPage: View {
  @EnvironmentObject var s: Store
  let document: LegalDocument
  @State private var russian: Bool?

  private static var cache = [String: [RulesBlock]]()

  private var blocks: [RulesBlock] {
    if let cached = Self.cache[document.resource] { return cached }
    guard let url = Bundle.main.url(forResource: document.resource, withExtension: "html"),
      let html = try? String(contentsOf: url, encoding: .utf8)
    else { return [] }
    let parsed = RulesParser.parse(html)
    Self.cache[document.resource] = parsed
    return parsed
  }

  var body: some View {
    let language = russian ?? s.russian
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Space.sm) {
          LegalLanguageChip(text: s.r("privacy_lang_ru"), selected: language) { russian = true }
          LegalLanguageChip(text: s.r("privacy_lang_en"), selected: !language) { russian = false }
        }
        if blocks.isEmpty {
          Text(s.t("The document could not be opened.", "Не удалось открыть документ."))
            .appFont(.body).foregroundStyle(ink).padding(.top, Space.lg)
        }
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          LegalBlockView(block: block, russian: language)
        }
      }
      .padding(.horizontal, Space.gutter).padding(.bottom, Space.xl)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .pageTitle(document == .rules ? s.r("community_rules_page_title") : s.r("privacy_policy_title"))
    .environment(
      \.openURL,
      OpenURLAction { url in LegalDocument.opens(url) ? .systemAction : .discarded })
  }
}

/// A RU or EN chip (`Widget.Material3.Chip.Filter` with no check icon, bold ink).
struct LegalLanguageChip: View {
  let text: String
  let selected: Bool
  let action: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
    Button(action: action) {
      Text(text).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
        .padding(.horizontal, Space.md)
        .frame(minWidth: 44, minHeight: 44)
        .background(selected ? tone("primary_light") : tone("surface"), in: shape)
        .overlay(shape.strokeBorder(selected ? Color.clear : tone("card_stroke"), lineWidth: Stroke.hairline))
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("legal." + text.lowercased())
  }
}

/// One block, styled as `PrivacyPolicyActivity.createView` styles it.
struct LegalBlockView: View {
  let block: RulesBlock
  let russian: Bool

  var body: some View {
    switch block.kind {
    case .title:
      text.appFont(.headline).foregroundStyle(ink).padding(.top, Space.lg)
        .accessibilityAddTraits(.isHeader)
    case .updated:
      text.appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink).padding(.top, Space.xs)
    case .heading:
      text.appFont(size: TextSize.titleSmall, weight: .bold).foregroundStyle(ink)
        .padding(.top, Space.xl2)
        .accessibilityAddTraits(.isHeader)
    case .paragraph:
      text.appFont(.body).foregroundStyle(ink).padding(.top, Space.sm)
    case .bullet:
      HStack(alignment: .top, spacing: Space.md) {
        Circle().fill(ink).frame(width: 5, height: 5).padding(.top, 7).accessibilityHidden(true)
        text.appFont(.body).foregroundStyle(ink)
      }
      .padding(.top, Space.sm)
    }
  }

  private var text: some View {
    Text(attributed).tint(tone("primary"))
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var attributed: AttributedString {
    var out = AttributedString()
    for run in block.runs(ru: russian) {
      var piece = AttributedString(run.text)
      if run.bold { piece.inlinePresentationIntent = .stronglyEmphasized }
      if let link = run.link, LegalDocument.opens(link) { piece.link = link }
      out += piece
    }
    return out
  }
}
