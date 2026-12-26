import Network
import SwiftUI

extension AndroidContent {
  static let bundled: AndroidContent? = {
    guard let url = Bundle.main.url(forResource: "AndroidContent", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return try? JSONDecoder().decode(AndroidContent.self, from: data)
  }()
}

/// The symptom checker without a photo (`activity_symptom_checker.xml`,
/// `SymptomCheckerActivity`): the intro, five question cards of chips, "See likely issues"
/// once two questions are answered, then the ranked care cards with "Take a photo instead"
/// and "Start over". The answers are scored by the server, so offline the amber notice shows
/// and the button waits.
struct Symptoms: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let content: AndroidContent
  @StateObject private var connection = SymptomConnection()
  @State private var form = SymptomForm()
  @State private var reply: SymptomReply?
  @State private var busy = false
  @State private var message: String?

  init(content: AndroidContent) { self.content = content }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if let reply { results(reply) } else { questionnaire }
      }
      .padding(.horizontal, Space.gutter).padding(.top, Space.lg).padding(.bottom, Space.xl3)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if !connection.online { OfflineNotice() }
    }
    .pageTitle(s.r("symptom_checker_title"))
    .snackbar($message)
  }

  // MARK: questions

  @ViewBuilder private var questionnaire: some View {
    Text(s.r("symptom_intro"))
      .appFont(.body).foregroundStyle(ink).lineSpacing(2)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.bottom, Space.md)
    ForEach(content.questions) { question in
      SymptomQuestionCard(question: question, form: $form)
        .disabled(busy)
        .padding(.top, 10)
    }
    Button {
      Task { await submit() }
    } label: {
      ButtonLabel(s.r("symptom_submit"), icon: "ic_care")
    }
    .appButton(.filled, fullWidth: true)
    .disabled(!form.canSubmit(online: connection.online, busy: busy))
    .accessibilityIdentifier("submitSymptoms")
    .padding(.top, Space.lg)
    if !form.enough {
      Text(s.r("symptom_need_more"))
        .appFont(.bodySmall).foregroundStyle(ink).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, Space.xs)
    }
    if busy {
      ProgressView().tint(leaf).frame(maxWidth: .infinity).padding(.top, Space.lg)
    }
  }

  // MARK: results

  @ViewBuilder private func results(_ reply: SymptomReply) -> some View {
    Text(s.r("symptom_results_title"))
      .appFont(size: TextSize.title, weight: .medium).foregroundStyle(ink)
      .accessibilityAddTraits(.isHeader)
    if reply.low_confidence {
      let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
      Text(s.r("symptom_low_confidence"))
        .appFont(.bodySmall).foregroundStyle(ink).lineSpacing(2)
        .padding(.horizontal, 14).padding(.vertical, Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone("surface"), in: shape)
        .overlay(shape.strokeBorder(tone("warning_amber"), lineWidth: Stroke.hairline))
        .padding(.top, Space.md)
    }
    ForEach(reply.results) { match in
      SymptomResultCard(match: match).padding(.top, Space.md)
    }
    Button {
      s.selected = nil
      dismiss()
      s.tab = 2
    } label: {
      Text(s.r("symptom_take_photo"))
    }
    .appButton(.filled, fullWidth: true)
    .padding(.top, Space.lg)
    Button {
      self.reply = nil
      form.reset()
    } label: {
      Text(s.r("symptom_start_over"))
    }
    .appButton(.outlined, fullWidth: true)
    .padding(.top, Space.sm)
  }

  func submit() async {
    guard form.canSubmit(online: connection.online, busy: busy) else { return }
    busy = true
    defer { busy = false }
    guard !s.demo else {
      message = s.r("symptom_error")
      return
    }
    do {
      reply = try await API.fetch(ScanRequests.symptoms(answers: form.answers, locale: s.locale))
    } catch APIError.quota {
      s.report(APIError.quota)
    } catch {
      message = s.r("symptom_error")
    }
  }
}

/// One question: its title (15 medium) over its options as single-choice chips, on a
/// `surface` card with 18 corners and the `card_stroke` outline.
struct SymptomQuestionCard: View {
  @EnvironmentObject var s: Store
  let question: AndroidContent.Question
  @Binding var form: SymptomForm

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.r(question.label))
        .appFont(size: 15, weight: .medium).foregroundStyle(ink)
        .accessibilityAddTraits(.isHeader)
      ChipFlow(spacing: Space.sm) {
        ForEach(question.options) { option in
          FilterChip(s.r(option.label), selected: form.isChosen(question.id, option.id)) {
            form.toggle(question.id, option.id)
          }
          .accessibilityIdentifier(question.id + "." + option.id)
        }
      }
    }
    .padding(.horizontal, Space.lg).padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("surface"), in: shape)
    .overlay(shape.strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
  }
}

/// One likely condition: "Most likely" or "Also possible", the name, the description, then
/// the treatment and prevention lists.
struct SymptomResultCard: View {
  @EnvironmentObject var s: Store
  let match: SymptomReply.Match

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    let top = match.rank <= 1
    let description = s.russian ? match.description_ru : match.description
    let treatment = s.russian ? match.treatment_ru : match.treatment
    let prevention = s.russian ? match.prevention_ru : match.prevention
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r(top ? "symptom_match_most_likely" : "symptom_match_possible").uppercased()).tracking(0.6)
        .appFont(size: TextSize.caption, weight: .medium)
        .foregroundStyle(top ? tone("primary") : ink)
      Text(s.russian ? match.name_ru : match.name_en)
        .appFont(size: 18, weight: .medium).foregroundStyle(ink)
        .padding(.top, Space.xxs)
      if !description.trimmingCharacters(in: .whitespaces).isEmpty {
        Text(description).appFont(.body).foregroundStyle(ink).lineSpacing(2)
          .padding(.top, 6)
      }
      if !treatment.isEmpty { list(s.r("symptom_treatment_label"), treatment) }
      if !prevention.isEmpty { list(s.r("symptom_prevention_label"), prevention) }
    }
    .padding(.horizontal, Space.lg).padding(.top, 14).padding(.bottom, Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("surface"), in: shape)
    .overlay(shape.strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
  }

  @ViewBuilder private func list(_ label: String, _ items: [String]) -> some View {
    Text(label).appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(tone("primary"))
      .padding(.top, 10)
    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
      HStack(alignment: .top, spacing: Space.sm) {
        Circle().fill(ink).frame(width: 5, height: 5).padding(.top, 7).accessibilityHidden(true)
        Text(item).appFont(.body).foregroundStyle(ink).lineSpacing(1)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.top, Space.xs)
    }
  }
}

/// Whether the phone has a network path (Android's `ConnectivityObserver`). Demo mode counts
/// as online so the questionnaire behaves the same in the UI tests.
@MainActor
final class SymptomConnection: ObservableObject {
  @Published private(set) var online = true
  private let monitor = NWPathMonitor()

  init() {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-UITest") { return }
    #endif
    monitor.pathUpdateHandler = { [weak self] path in
      let reachable = path.status == .satisfied
      Task { @MainActor in self?.online = reachable }
    }
    monitor.start(queue: DispatchQueue(label: "symptom.connection"))
  }

  deinit { monitor.cancel() }
}

/// Treatment steps and a prevention list, in the label ink.
struct Advice: View {
  @EnvironmentObject var s: Store
  let treatment, prevention: [String]
  var body: some View {
    if !treatment.isEmpty {
      Text(ResultCopy.treatment(s)).appFont(.title).foregroundStyle(ink)
      BulletList(items: treatment)
    }
    if !prevention.isEmpty {
      Text(ResultCopy.prevention(s)).appFont(.title).foregroundStyle(ink)
      BulletList(items: prevention)
    }
  }
}

/// The basic offline care of a class (an offline result's care card).
struct OfflineCare: View {
  @EnvironmentObject var s: Store
  let card: AndroidContent.Card
  var body: some View {
    Text(s.russian ? card.descriptionRu : card.descriptionEn).appFont(.body).foregroundStyle(ink)
    Text(s.russian ? card.actionRu : card.actionEn).appFont(.bodyMedium).foregroundStyle(ink)
    VStack(alignment: .leading, spacing: 6) {
      StatusPill(
        s.t("Water every \(card.days) days", "Полив: раз в \(card.days) дн."), icon: "ic_watering",
        status: .neutral)
      StatusPill(s.t("Humidity: ", "Влажность: ") + card.humidity, icon: "ic_humidity", status: .plain)
      StatusPill(
        card.light == "bright_indirect"
          ? s.t("Light: bright, indirect", "Свет: яркий рассеянный") : card.light,
        icon: "ic_light", status: .warning)
      StatusPill(
        s.t("Check again in \(card.follow) days", "Повторный осмотр через \(card.follow) дн."),
        icon: "ic_calendar", status: .brand)
    }
    Advice(
      treatment: s.russian ? card.treatmentRu : card.treatmentEn,
      prevention: s.russian ? card.preventionRu : card.preventionEn)
  }
}
