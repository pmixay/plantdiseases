import SwiftUI

/// Android's `DiseaseAppearanceDialog` (the question mark beside the verdict): what the
/// problem looks like on the guide's example photo, its description and a link to the guide.
struct ResultAppearance: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let classKey: String?
  let name: String
  let description: String

  private var topic: GuideTopic? { GuideTopics.topic(forClass: classKey) }

  var body: some View {
    NavigationStack {
      SheetScaffold(s.r("example_photos_label"), close: { dismiss() }) {
        Text(name).appFont(.title).foregroundStyle(ink)
        if let topic {
          BundledPhoto(name: topic.photoName).scaledToFill()
            .frame(height: 240).frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .accessibilityHidden(true)
        }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(s.r("description_label")).appFont(.title).foregroundStyle(ink)
            Text(text).appFont(.body).foregroundStyle(ink)
          }
        }
        if let topic {
          NavigationLink {
            GuideTopicView(topic: topic)
          } label: {
            ButtonLabel(s.r("result_learn_more"), icon: "ic_guide")
          }
          .appButton(.text)
          .accessibilityIdentifier("appearanceGuide")
        }
      }
      .toolbar(.hidden, for: .navigationBar)
      .pageBackground()
    }
    .presentationDetents([.medium, .large])
  }
}
