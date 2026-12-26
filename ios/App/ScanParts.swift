import SwiftUI

/// A failed request: title, one line, a retry button, and for a refused allowance the sign-in
/// or plans button.
struct ScanProblemCard: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let problem: ScanProblem
  var retry: (() -> Void)?
  @State private var plans = false

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.sm) {
        Icon("ic_warning", size: 20, tinted: true).foregroundStyle(tone("disease_red"))
        Text(problem.title(s)).appFont(.title).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      Text(problem.detail(s)).appFont(.body).foregroundStyle(ink)
      HStack(spacing: Space.sm) {
        if problem.retryable, let retry {
          Button(s.r("retry"), action: retry).appButton(.outlined)
            .accessibilityIdentifier("retry")
        }
        switch problem.refusal?.offer {
        case .signIn:
          Button(MeteredRefusal.signInButton(s)) {
            Task { _ = await session.requireAccount(.plans) }
          }
          .appButton(.filled)
        case .plans:
          Button(MeteredRefusal.plansButton(s)) { plans = true }.appButton(.filled)
        default:
          EmptyView()
        }
      }
      .padding(.top, Space.xs)
    }
    .statusPanel(.disease)
    .navigationDestination(isPresented: $plans) { PlansView() }
    .accessibilityElement(children: .contain)
  }
}

/// A titled card of the result page (`App.GlassCard` with a 16 semibold title).
struct ResultSection<Content: View>: View {
  let title: String
  var icon: String? = nil
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: Space.sm) {
        if let icon {
          if icon.hasPrefix("ic_") {
            Icon(icon, size: 20).foregroundStyle(tone("primary"))
          } else {
            Image(systemName: icon).foregroundStyle(tone("primary")).accessibilityHidden(true)
          }
        }
        Text(title).appFont(.title).foregroundStyle(ink)
      }
      content
    }
    .surfaceCard()
  }
}

/// A bulleted list (`SectionUiKit.bulletRow`). The bullet is a drawn dot, not a character.
struct BulletList: View {
  let items: [String]
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(items.indices, id: \.self) { i in
        BulletRow(text: items[i])
      }
    }
  }
}

/// Text with the light markup of the AI replies: bold runs and links to guide pages.
struct MarkupView: View {
  @EnvironmentObject var s: Store
  let raw: String
  var body: some View {
    let pieces = MarkupText.pieces(raw)
    VStack(alignment: .leading, spacing: 6) {
      Text(attributed(pieces))
      ForEach(guideKeys(pieces), id: \.self) { key in
        NavigationLink {
          GuideTopicView(topic: GuideTopic(id: key))
        } label: {
          ButtonLabel(names[key]?[s.russian ? 1 : 0] ?? key, icon: "ic_guide")
        }
        .appButton(.text)
      }
    }
  }
  private func attributed(_ pieces: [MarkupText.Piece]) -> AttributedString {
    var out = AttributedString()
    for piece in pieces {
      switch piece {
      case .text(let t): out += AttributedString(t)
      case .bold(let t):
        var run = AttributedString(t)
        run.inlinePresentationIntent = .stronglyEmphasized
        out += run
      case .guide(let key): out += AttributedString(names[key]?[s.russian ? 1 : 0] ?? key)
      }
    }
    return out
  }
  private func guideKeys(_ pieces: [MarkupText.Piece]) -> [String] {
    var seen = [String]()
    for case .guide(let key) in pieces where !seen.contains(key) { seen.append(key) }
    return seen
  }
}
