import SwiftUI
import UIKit

/// "Identify my plant" (activity_species_identify.xml, SpeciesIdentifyActivity): the same
/// camera page as the scanner in identify mode, with a close button at the top left. A photo
/// is cropped, sent for identification under a dark scrim with a spinner, and the panel that
/// slides up over the camera controls shows the best match as the species card (which opens
/// the species page) or a status line, with Retake.
struct SpeciesIdentifyView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss

  @State private var cropping: UIImage?
  @State private var round = 0
  @State private var identifying = false
  @State private var species: String?
  @State private var status: String?
  /// Shown after a used-up allowance: "Try this photo again".
  @State private var retry = false
  @State private var photo: Data?

  private var panelShown: Bool { species != nil || status != nil }

  var body: some View {
    ZStack {
      ScannerCameraScreen(identify: true, active: cropping == nil) { image in
        round += 1
        cropping = image
      }
      if panelShown {
        VStack {
          Spacer()
          panel
        }
        .transition(.move(edge: .bottom))
      }
      if identifying {
        Color.black.opacity(0.6).ignoresSafeArea()
        ProgressView().tint(Color.white).controlSize(.large)
      }
      if let cropping {
        CropEditor(
          image: cropping,
          done: { (data: Data) in
            self.cropping = nil
            identify(data)
          },
          cancel: { self.cropping = nil }
        )
        .id(round)
      }
    }
    .overlay(alignment: .topLeading) {
      if cropping == nil { closeButton }
    }
    .animation(.easeOut(duration: 0.25), value: panelShown)
    .toolbar(.hidden, for: .navigationBar)
    .pushedPage()
  }

  // MARK: pieces

  private var closeButton: some View {
    Button {
      dismiss()
    } label: {
      Icon("ic_close", size: 24).frame(width: 24, height: 24)
    }
    .glassButton()
    .buttonBorderShape(.circle)
    .accessibilityLabel(Text(s.r("close")))
    .accessibilityIdentifier("identifyClose")
    .padding(Space.md)
  }

  /// The candidate panel: a `surface` card, 22 corners, 12 from the edges, 16 inside.
  private var panel: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let species {
        Text(s.r("species_card_title"))
          .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        SpeciesInfoCard(name: species).padding(.top, Space.md)
      } else if let status {
        Text(status)
          .appFont(.bodySmall).foregroundStyle(ink)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, Space.xs)
      }
      if retry {
        HStack {
          Spacer()
          Button {
            if let photo { identify(photo) }
          } label: {
            Text(s.r("metered_retry_photo"))
          }
          .appButton(.outlined)
        }
        .padding(.top, Space.md)
      }
      HStack {
        Spacer()
        Button(action: retake) { Text(s.r("identify_retake")) }
          .appButton(.text)
          .accessibilityIdentifier("identifyRetake")
      }
      .padding(.top, Space.xs)
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    .shadow(color: Color.black.opacity(0.18), radius: 6, y: 2)
    .padding(Space.md)
  }

  // MARK: actions

  private func retake() {
    photo = nil
    species = nil
    status = nil
    retry = false
  }

  private func identify(_ data: Data) {
    photo = data
    species = nil
    status = nil
    retry = false
    guard !s.demo else {
      status = s.r("identify_failed")
      return
    }
    identifying = true
    Task {
      defer { identifying = false }
      do {
        let reply: SpeciesIdentification = try await API.fetch(
          ScanRequests.identify(data, locale: s.locale))
        switch SpeciesIdentifyAnswer.of(reply) {
        case .species(let scientific, _):
          species = scientific
        case .status(let name):
          if name == "identify_shared_budget_unavailable" || name == "identify_unavailable" {
            status = s.t("Species identification is unavailable. Try again later.",
              "Определение вида недоступно. Повторите попытку позже.")
          } else {
            status = s.r(name)
          }
        }
      } catch {
        let problem = session.problem(error, .identify)
        if problem.refusal != nil {
          status = problem.title(s)
          retry = true
          s.report(error)
        } else {
          status = s.r("identify_failed")
        }
      }
    }
  }
}
