import SwiftUI

/// One guide article as its own screen (`activity_guide_detail.xml`): the icon on the red
/// disc and the title, the short description, the example photo and the section cards,
/// then "Scan a plant for this".
struct GuideArticlePage: View {
  @EnvironmentObject var s: Store
  let article: GuideArticle

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        header.padding(.bottom, Space.md)
        let description = s.r(article.descriptionName)
        if !description.trimmingCharacters(in: .whitespaces).isEmpty {
          Text(description).appFont(.body).foregroundStyle(ink).lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Space.md)
        }
        GuideArticleBody(article: article)
        Button {
          s.selected = nil
          s.tab = 2
        } label: {
          ButtonLabel(s.r("guide_detail_scan"), icon: "ic_scan")
        }
        .appButton(.filled, fullWidth: true)
        .padding(.top, Space.md)
        .accessibilityIdentifier("guideScan")
      }
      .padding(.horizontal, Space.gutter).padding(.top, Space.lg).padding(.bottom, Space.xl3)
    }
    .pageTitle(s.r(article.titleName))
  }

  private var header: some View {
    HStack(spacing: Space.md) {
      Icon(article.icon, size: 30, tinted: true)
        .foregroundStyle(tone("disease_red"))
        .frame(width: 56, height: 56)
        .background(tone("disease_red_bg"), in: Circle())
      Text(s.r(article.titleName))
        .appFont(size: TextSize.title, weight: .medium).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
  }
}

/// The guide tab's article sheet (`sheet_guide_detail.xml`): the icon disc, the title and
/// the glass close button over the article. Opens at full height, as Android expands it.
struct GuideSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let article: GuideArticle

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: Space.md) {
          Icon(article.icon, size: 32, tinted: true)
            .foregroundStyle(tone("primary"))
            .frame(width: 40, height: 40)
            .background(tone("icon_bg"), in: Circle())
          Text(s.r(article.titleName))
            .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
          Button {
            dismiss()
          } label: {
            Icon("ic_close", size: 20).foregroundStyle(ink).frame(width: 32, height: 32)
          }
          .glassButton()
          .buttonBorderShape(.circle)
          .accessibilityLabel(Text(s.r("close")))
          .accessibilityIdentifier("sheetClose")
        }
        .padding(Space.xl)
        ScrollView {
          GuideArticleBody(article: article)
            .padding(.horizontal, Space.xl).padding(.bottom, Space.xl3)
        }
      }
      .background(tone("surface").ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
  }
}

/// The article body both screens share (`GuideContentRenderer`): "What it looks like" with
/// the example photo, the intro, and one card per section. In-text links open the tools,
/// the symptom checker or another article.
struct GuideArticleBody: View {
  @EnvironmentObject var s: Store
  let article: GuideArticle
  @State private var token: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if GuideCatalog.photoIDs.contains(article.id) { photo.padding(.bottom, Space.lg) }
      ForEach(Array(GuideArticleText.sections(s.r(article.contentName)).enumerated()), id: \.offset) {
        _, section in
        if let header = section.header {
          GuideSectionCard(header: header, text: section.body).padding(.bottom, Space.md)
        } else {
          GuideText.linked(section.body)
            .appFont(size: 15).foregroundStyle(ink).lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 14)
        }
      }
    }
    .environment(
      \.openURL,
      OpenURLAction { url in
        guard let found = GuideText.token(url) else { return .systemAction }
        token = found
        return .handled
      }
    )
    .navigationDestination(
      isPresented: Binding(get: { token != nil }, set: { if !$0 { token = nil } })
    ) {
      GuideLinkDestination(token: token ?? "")
    }
  }

  private var photo: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.r("example_photos_label")).tracking(0.72)
        .appFont(size: TextSize.caption, weight: .medium)
        .foregroundStyle(tone("primary"))
      Group {
        if let name = GuideCatalog.bundledPhoto(article.id) {
          BundledPhoto(name: name).scaledToFill()
        } else {
          RemotePhoto(
            url: s.demo ? nil : GuideCatalog.photoURL(article.id, root: API.root), corner: Radius.md)
        }
      }
      .frame(maxWidth: .infinity).frame(height: 190)
      .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
      .accessibilityLabel(Text(s.r(article.titleName)))
    }
  }
}

/// One accent-headed section card of an article: `surface_variant`, 14 corners, the header
/// in upper case and `primary`, the lines with their bullets and step numbers hanging.
struct GuideSectionCard: View {
  let header: String
  let text: String

  var lines: [GuideArticleText.Line] { GuideArticleText.lines(text) }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(alignment: .leading, spacing: 6) {
      Text(header.uppercased()).tracking(0.72)
        .appFont(size: TextSize.caption, weight: .medium)
        .foregroundStyle(tone("primary"))
        .accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: 3) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          GuideLineView(line: line)
        }
      }
    }
    .padding(.horizontal, Space.lg).padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("surface_variant"), in: shape)
    .overlay(shape.strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
  }
}

/// One line of a section: a bullet dot or a step number in a 20pt column, the text beside.
struct GuideLineView: View {
  let line: GuideArticleText.Line

  var body: some View {
    switch line.marker {
    case .none:
      if line.text.isEmpty {
        Color.clear.frame(height: 6)
      } else {
        text
      }
    case .bullet:
      HStack(alignment: .top, spacing: 0) {
        Circle().fill(ink).frame(width: 5, height: 5).padding(.top, 8)
          .frame(width: 20, alignment: .leading)
          .accessibilityHidden(true)
        text
      }
    case .number(let number):
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(number).appFont(size: 15).foregroundStyle(ink)
          .frame(width: 20, alignment: .leading)
        text
      }
    }
  }

  private var text: some View {
    GuideText.linked(line.text)
      .appFont(size: 15).foregroundStyle(ink).lineSpacing(3)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Where an in-article link leads (`ContentLinks.open`).
struct GuideLinkDestination: View {
  let token: String

  var body: some View {
    if token == "tool:water" {
      WaterCalculatorView()
    } else if token == "tool:light" {
      LightMeterView()
    } else if token == "tool:symptom", let content = AndroidContent.bundled {
      Symptoms(content: content)
    } else if token.hasPrefix("guide:"), let article = GuideCatalog.article(String(token.dropFirst(6))) {
      GuideArticlePage(article: article)
    } else {
      EmptyView()
    }
  }
}
