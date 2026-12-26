import SwiftUI

/// The AI plant doctor (Android `DoctorChatSheet`, `sheet_doctor_chat.xml`): a rounded sheet
/// in the bottom sheet's own colour (`surface_container_low`) with its drag handle, a header
/// pill with the doctor's icon, the plant and a clear button, the conversation as bubbles with
/// their time, and an input pill whose hint rotates through the example questions. The
/// conversation is kept per scan on the phone; clearing it starts a new server session as
/// well. The server keeps its own history by session id, so the app sends one question per
/// turn.
struct DoctorView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  let scan: Scan
  @State private var transcript = DoctorTranscript()
  @State private var loaded = false
  @State private var draft = ""
  @State private var sending = false
  @State private var tick = 0
  @State private var note: String?
  @State private var confirmAI = false
  @State private var agreed = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var typing: Bool

  init(scan: Scan) { self.scan = scan }

  private var hints: [String] {
    [s.r("doctor_hint"), s.r("doctor_q1"), s.r("doctor_q2"), s.r("doctor_q3")]
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        // The header starts below the drag handle, as Android's sits 24 from the top.
        header
          .padding(.horizontal, Space.lg).padding(.top, Space.xl2).padding(.bottom, Space.xs)
        GeometryReader { page in
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
              ForEach(Array(transcript.entries.enumerated()), id: \.offset) { index, entry in
                bubble(entry, widest: page.size.width * 0.78).id(index)
              }
              if sending { thinking.id("thinking") }
            }
            .padding(.horizontal, Space.xl).padding(.vertical, Space.md)
          }
          .scrollDismissesKeyboard(.interactively)
          .onChange(of: transcript.entries.count) {
            withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(transcript.entries.count - 1, anchor: .bottom) }
          }
          .onChange(of: sending) {
            if sending { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo("thinking", anchor: .bottom) } }
          }
          .onAppear {
            if !transcript.entries.isEmpty {
              proxy.scrollTo(transcript.entries.count - 1, anchor: .bottom)
            }
          }
        }
        }
      }
      // Android's layout no longer paints `background` over the sheet: the Material sheet's
      // own colour shows, in its rounded shape.
      .background(tone("surface_container_low").ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
      .bottomBar { inputBar }
      .snackbar($note)
      .alert(s.r("doctor_title"), isPresented: $confirmAI) {
        Button(s.r("cancel"), role: .cancel) {}
        Button(s.r("doctor_send")) {
          agreed = true
          send()
        }
      } message: {
        Text(s.t(
          "Send this conversation to OpenAI through PlantDiseases? Your questions, recent messages and plant diagnosis are shared for advice. Leave out personal details.",
          "Отправить переписку в OpenAI через PlantDiseases? Для совета передаются ваши вопросы, недавние сообщения и диагноз растения. Не указывайте личные данные."))
      }
      .task(id: reduceMotion) {
        guard !reduceMotion else { return }
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(3.5))
          if draft.isEmpty { withAnimation(.easeInOut(duration: 0.25)) { tick += 1 } }
        }
      }
      .onAppear(perform: load)
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
  }

  // MARK: header

  /// The plant's name, else the scan's species in the app's language, else the verdict.
  private var subtitle: String {
    let d = scan.result
    if d.reason != nil { return s.r("inconclusive_diagnosis_name") }
    if let id = scan.plantID, let plant = s.garden.plants.first(where: { $0.id == id }) {
      return plant.name
    }
    let common = d.species?.best?.common_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let latin = ResultState.speciesName(d)
    if !common.isEmpty, !s.russian || SpeciesNames.hasCyrillic(common) { return common }
    return latin ?? d.title(s.russian)
  }

  private var header: some View {
    HStack(spacing: Space.md) {
      IconBadge(icon: "ic_doctor_chat", size: 44, iconSize: 28, tint: tone("primary"))
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("doctor_title")).appFont(size: TextSize.title, weight: .bold).foregroundStyle(ink)
          .accessibilityAddTraits(.isHeader)
        Text(subtitle).appFont(.body).foregroundStyle(ink).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: clear) {
        Icon("ic_delete", size: 24).foregroundStyle(tone("primary")).frame(width: 48, height: 48)
      }
      .buttonStyle(.plain)
      .disabled(transcript.entries.isEmpty)
      .accessibilityLabel(Text(s.r("doctor_clear")))
      .accessibilityIdentifier("doctorClear")
      Button {
        dismiss()
      } label: {
        Icon("ic_close", size: 20).foregroundStyle(ink).frame(width: 32, height: 32)
      }
      .glassButton()
      .buttonBorderShape(.circle)
      .accessibilityLabel(Text(s.r("close")))
      .accessibilityIdentifier("doctorClose")
    }
    .padding(.leading, Space.sm).padding(.trailing, Space.xs).padding(.vertical, Space.sm)
    .background(tone("surface"), in: Capsule())
    .overlay(Capsule().strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
  }

  // MARK: bubbles

  private func bubble(_ entry: DoctorTranscript.Entry, widest: CGFloat) -> some View {
    let user = entry.role == "user"
    return VStack(alignment: .trailing, spacing: Space.xs) {
      Group {
        if user {
          Text(entry.text)
        } else {
          MarkupView(raw: entry.text)
        }
      }
      .appFont(size: 15)
      .foregroundStyle(tone("chat_bubble_text"))
      .lineSpacing(3)
      .fixedSize(horizontal: false, vertical: true)
      Text(Self.time.string(from: entry.at))
        .appFont(.caption).foregroundStyle(tone("chat_bubble_text"))
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .background(
      user ? tone("chat_bubble_user_bg") : tone("chat_bubble_bot_bg"),
      in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        .strokeBorder(tone("glass_stroke"), lineWidth: Stroke.hairline)
    )
    .frame(maxWidth: max(120, widest), alignment: user ? .trailing : .leading)
    .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    .accessibilityElement(children: .combine)
  }

  /// Android's bubble time, HH:mm.
  private static let time: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    return formatter
  }()

  private var thinking: some View {
    HStack(spacing: Space.sm) {
      ProgressView().tint(tone("primary"))
      Text(s.r("doctor_thinking")).appFont(size: 15).foregroundStyle(tone("chat_bubble_text"))
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .background(
      tone("chat_bubble_bot_bg"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
  }

  // MARK: input

  private var inputBar: some View {
    HStack(spacing: Space.sm) {
      ZStack(alignment: .leading) {
        if draft.isEmpty {
          Text(hints[((tick % hints.count) + hints.count) % hints.count])
            .appFont(.body).foregroundStyle(ink).lineLimit(1)
            .id(tick)
            .transition(.asymmetric(
              insertion: .move(edge: .bottom).combined(with: .opacity),
              removal: .move(edge: .top).combined(with: .opacity)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        TextField("", text: $draft, axis: .vertical)
          .appFont(.body).foregroundStyle(ink)
          .lineLimit(1...4).focused($typing).submitLabel(.send)
          .onSubmit(send)
          .accessibilityLabel(Text(s.r("doctor_hint")))
          .accessibilityIdentifier("doctorInput")
      }
      .padding(.vertical, Space.sm)
      .clipped()
      Button(action: send) {
        Icon("ic_arrow_up", size: 20).foregroundStyle(tone("on_primary"))
          .frame(width: 44, height: 44)
          .background(tone("primary"), in: Circle())
      }
      .buttonStyle(.plain)
      .opacity(canSend ? 1 : 0.5)
      .disabled(!canSend)
      .accessibilityLabel(Text(s.r("doctor_send")))
      .accessibilityIdentifier("doctorSend")
    }
    .padding(.leading, Space.lg).padding(.trailing, 6).padding(.vertical, 6)
    .glass(corner: 28, interactive: true)
    .padding(.horizontal, Space.lg).padding(.top, Space.xs).padding(.bottom, Space.sm)
  }

  private var canSend: Bool { !sending && DoctorChat.prepared(draft) != nil }

  // MARK: data

  private var file: URL { s.doctorFile(scan.id) }

  private func load() {
    guard !loaded else { return }
    loaded = true
    if let data = try? Data(contentsOf: file),
      let saved = try? JSONDecoder().decode(DoctorTranscript.self, from: data)
    {
      transcript = saved
    }
  }

  private func persist() {
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(transcript).write(
        to: file, options: [.atomic, .completeFileProtection])
    } catch {
      note = s.t("Could not save this conversation on your phone.",
        "Не удалось сохранить переписку на телефоне.")
    }
  }

  private func clear() {
    agreed = false
    transcript.clear()
    sending = false
    persist()
  }

  private func send() {
    guard let text = DoctorChat.prepared(draft), !sending else { return }
    guard !s.demo else { return }
    guard agreed else {
      confirmAI = true
      return
    }
    draft = ""
    transcript.add("user", text)
    persist()
    sending = true
    let epoch = transcript.epoch
    let context = DoctorChat.context(scan.result, russian: s.russian)
    let sessionID = DoctorChat.sessionID(scan: scan.id, epoch: epoch)
    Task {
      let answer: String
      do {
        let reply: DoctorReply = try await API.fetch(
          ScanRequests.chat(
            session: sessionID, message: text, locale: s.locale, diagnosis: context))
        if reply.available != false, let text = reply.reply,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          answer = text
        } else if reply.reason == "no_api_key" {
          answer = failureText(.noKey)
        } else if let fallback = reply.fallback,
          !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          answer = fallback
        } else {
          answer = failureText(DoctorTranscript.failure(reason: reply.reason))
        }
      } catch {
        if case APIError.quota = error {
          s.report(error)
          answer = session.problem(error, .chat).title(s)
        } else if case APIError.signInRequired = error {
          s.report(error)
          answer = session.problem(error, .chat).title(s)
        } else {
          answer = failureText(DoctorTranscript.failure(error: error))
        }
      }
      // A clear while the question was out leaves its answer behind.
      guard transcript.epoch == epoch else { return }
      sending = false
      transcript.add("bot", answer)
      persist()
    }
  }

  private func failureText(_ failure: DoctorTranscript.Failure) -> String {
    switch failure {
    case .turnCap: return s.r("chat_err_turn_cap")
    case .tokenCap: return s.r("chat_err_token_cap")
    case .noKey: return s.r("chat_err_unavailable")
    case .rejected: return s.r("chat_err_message_rejected")
    case .noReply: return s.r("chat_err_no_reply")
    case .unavailable: return s.r("chat_err_unavailable")
    case .noNetwork: return s.r("chat_err_no_network")
    case .timeout: return s.r("chat_err_timeout")
    case .rateLimit: return s.r("chat_err_rate_limit")
    case .generic: return s.r("chat_err_generic")
    }
  }
}
