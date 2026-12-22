import SwiftUI
import UIKit

/// First launch: a local guided tour, followed by the existing privacy disclosure.
struct Onboarding: View {
  @EnvironmentObject var s: Store
  @AppStorage("introPreviewSeen") private var previewSeen = false
  @State private var disclosure: Bool
  let finish: () -> Void

  init(finish: @escaping () -> Void) {
    self.finish = finish
    _disclosure = State(initialValue: UserDefaults.standard.bool(forKey: "introPreviewSeen"))
  }

  var body: some View {
    NavigationStack {
      if disclosure {
        OnboardingDisclosure(finish: finish)
      } else {
        GuidedTour {
          if !s.demo { previewSeen = true }
          withAnimation(.easeOut(duration: 0.25)) { disclosure = true }
        }
      }
    }
  }
}

/// The privacy page (`activity_onboarding.xml`): the leaf badge, the title, the rows on
/// how photos are handled, the privacy policy link, the agreement line and "Agree and
/// start". The feedback sheet separately discloses correction uploads for training.
struct OnboardingDisclosure: View {
  @EnvironmentObject var s: Store
  let finish: () -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        IconBadge(icon: "ic_leaf", size: 88, iconSize: 44)
        Text(s.r("onboarding_title")).appFont(.headline).foregroundStyle(ink)
          .multilineTextAlignment(.center).padding(.top, Space.lg)
        VStack(alignment: .leading, spacing: Space.xl) {
          row(title: s.r("onboarding_secure_title"), text: s.r("onboarding_secure_body")) {
            Icon("ic_shield_check", size: 24)
          }
          row(
            title: s.t("Online scans", "Онлайн-сканы"),
            text: s.t(
              "Online scans send a plant photo to PlantDiseases. Pl@ntNet may receive it to identify the species. Signed-in requests use your account for daily limits. Offline scans stay on your phone.",
              "Для онлайн-скана фото растения отправляется в PlantDiseases. Сервис Pl@ntNet может получить его для определения вида. После входа дневные лимиты учитываются по аккаунту. Офлайн-сканы остаются на телефоне.")
          ) {
            Icon("ic_lock", size: 24)
          }
          row(
            title: s.t("Plant care", "Уход за растениями"),
            text: s.t(
              "For care advice and species information, PlantDiseases may send the species and diagnosis to OpenAI. Leave personal information out of plant names and questions.",
              "Для советов по уходу и сведений о растении PlantDiseases может отправить название вида и диагноз в OpenAI. Не указывайте личные данные в названиях растений и вопросах.")
          ) {
            Icon("ic_leaf", size: 24)
          }
        }
        .padding(.top, Space.xl3)
        NavigationLink {
          PrivacyPolicyView()
        } label: {
          Text(s.r("consent_privacy_link")).appFont(size: TextSize.titleSmall, weight: .medium)
            .foregroundStyle(tone("primary"))
            .padding(.horizontal, Space.md).frame(minHeight: 48)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("privacyPolicy")
        .padding(.top, Space.lg)
        Text(s.t(
          "By starting, you agree to the uses described above when you choose these features.",
          "Начиная работу, вы соглашаетесь с описанной выше обработкой данных при использовании этих функций."))
          .appFont(size: TextSize.bodySmall, weight: .bold)
          .foregroundStyle(ink).multilineTextAlignment(.center)
          .padding(.top, Space.md)
      }
      .padding(.horizontal, Space.xl2).padding(.top, Space.xl3).padding(.bottom, Space.lg)
      .frame(maxWidth: .infinity)
    }
    .pageBackground()
    .toolbar(.hidden, for: .navigationBar)
    .bottomBar {
      ActionBar {
        Button(action: finish) {
          Text(s.r("onboarding_start")).appFont(size: TextSize.titleSmall, weight: .medium)
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .glassButton(prominent: true)
        .controlSize(.large)
        .accessibilityIdentifier("start")
      }
    }
  }

  /// A 48pt icon circle beside a 16 bold title and its 14 text.
  private func row<Glyph: View>(title: String, text: String, @ViewBuilder glyph: () -> Glyph)
    -> some View
  {
    HStack(alignment: .center, spacing: Space.lg) {
      glyph().foregroundStyle(tone("primary"))
        .frame(width: 48, height: 48)
        .background(tone("icon_bg"), in: Circle())
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(title).appFont(size: TextSize.titleSmall, weight: .bold).foregroundStyle(ink)
        Text(text).appFont(.body).foregroundStyle(ink)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}
