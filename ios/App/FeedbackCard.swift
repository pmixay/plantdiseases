import SwiftUI

/// Android's feedback card on the result (`card_feedback`, `FeedbackController`): "Was this
/// diagnosis correct?" with Correct and Wrong, or, under a rejection, the single "This is a
/// plant" behind a confirmation. A "Wrong" opens the correction sheet; a correction also
/// uploads the photo, as Android does. Feedback goes only with the response's receipt, once
/// per scan.
struct FeedbackCard: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let scan: Scan
  let kind: ResultState.FeedbackKind
  @State private var sent = false
  @State private var sending = false
  @State private var expired = false
  @State private var correcting = false
  @State private var confirmPlant = false

  init(scan: Scan, kind: ResultState.FeedbackKind) {
    self.scan = scan
    self.kind = kind
    _sent = State(
      initialValue: UserDefaults.standard.bool(forKey: FeedbackFlow.storageKey + scan.id.uuidString))
  }

  var body: some View {
    if kind != .none, scan.result.feedback_receipt != nil {
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("feedback_title")).appFont(.title).foregroundStyle(ink)
        Text(kind == .isAPlant ? s.r("feedback_nap_subtitle") : s.r("feedback_subtitle"))
          .appFont(.bodySmall).foregroundStyle(ink)
          .padding(.top, Space.xs)
        if !sent && !expired {
          buttons.padding(.top, Space.md).disabled(sending)
        }
        if let status {
          Text(status).appFont(.bodySmall).foregroundStyle(tone("primary"))
            .padding(.top, Space.sm)
            .accessibilityIdentifier("feedbackStatus")
        }
      }
      .surfaceCard()
      .sheet(isPresented: $correcting) {
        FeedbackCorrectionSheet(predicted: predictedName) { choice, reason in
          submit(correct: false, corrected: choice, reason: reason)
        }
        .presentationDetents([.large])
      }
      .alert(s.r("feedback_is_a_plant"), isPresented: $confirmPlant) {
        Button(s.r("cancel"), role: .cancel) {}
        Button(s.r("feedback_send")) {
          submit(correct: false, corrected: "is_a_plant", reason: nil)
        }
      } message: {
        Text(s.r("feedback_is_a_plant_body"))
      }
    }
  }

  private var status: String? {
    if expired { return s.r("feedback_expired") }
    if sent { return s.r("feedback_sent") }
    if sending { return s.r("feedback_sending") }
    return nil
  }

  @ViewBuilder private var buttons: some View {
    if kind == .isAPlant {
      Button {
        confirmPlant = true
      } label: {
        ButtonLabel(s.r("feedback_is_a_plant"), icon: "ic_healthy")
      }
      .appButton(.filled, fullWidth: true)
      .accessibilityIdentifier("feedbackIsPlant")
    } else {
      HStack(spacing: Space.sm) {
        Button {
          submit(correct: true, corrected: nil, reason: nil)
        } label: {
          ButtonLabel(s.r("feedback_yes"), icon: "ic_healthy").lineLimit(1)
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("feedbackYes")
        Button {
          correcting = true
        } label: {
          ButtonLabel(s.r("feedback_no"), icon: "ic_warning").lineLimit(1)
        }
        .appButton(.outlined, fullWidth: true)
        .accessibilityIdentifier("feedbackNo")
      }
    }
  }

  /// The verdict the sheet says "We diagnosed": the class's feedback label, else the name.
  private var predictedName: String? {
    if let key = ResultVerdict.classKey(scan.result), FeedbackFlow.choices.contains(key) {
      return s.r(FeedbackFlow.classLabel(key))
    }
    let name = s.russian ? scan.result.disease_name_ru : scan.result.disease_name
    return name?.isEmpty == false ? name : nil
  }

  private func submit(correct: Bool, corrected: String?, reason: String?) {
    guard let receipt = scan.result.feedback_receipt, !sending else { return }
    sending = true
    Task {
      defer { sending = false }
      // The demo mode of the UI tests sends nothing: the answer is taken as sent.
      if s.demo {
        finish()
        return
      }
      do {
        if !correct, let jpeg = try? Data(contentsOf: s.photo(scan)) {
          do {
            let _: FeedbackReply = try await API.fetch(
              ScanRequests.feedbackImage(
                receipt: receipt, correct: correct, correctedClass: corrected, reason: reason,
                image: jpeg))
          } catch where FeedbackFlow.photoRefused(error) {
            // The photo was not accepted, the answer still counts: send the label alone.
            _ = try await API.send(
              ScanRequests.feedback(
                receipt: receipt, correct: correct, correctedClass: corrected, reason: reason))
          }
        } else {
          _ = try await API.send(
            ScanRequests.feedback(
              receipt: receipt, correct: correct, correctedClass: corrected, reason: reason))
        }
        finish()
      } catch {
        switch FeedbackFlow.outcome(error) {
        case .finished:
          expired = true
          UserDefaults.standard.set(true, forKey: FeedbackFlow.storageKey + scan.id.uuidString)
        case .unavailable, .retry:
          if case APIError.server(let status, _) = error, status == 429 {
            s.message = s.r("feedback_rate_limited")
          } else {
            s.message = s.r("feedback_failed")
          }
        }
      }
    }
  }

  private func finish() {
    sent = true
    UserDefaults.standard.set(true, forKey: FeedbackFlow.storageKey + scan.id.uuidString)
  }
}

/// Android's `FeedbackCorrectionSheet`: what the model said, the right label among all twelve
/// (a choice is required), an optional reason, Cancel and Send.
struct FeedbackCorrectionSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let predicted: String?
  let send: (String, String?) -> Void
  @State private var choice: String?
  @State private var reason: String?

  var body: some View {
    SheetScaffold(s.r("feedback_sheet_title")) {
      Text(s.r("feedback_sheet_subtitle")).appFont(.bodySmall).foregroundStyle(ink)
      if let predicted {
        HStack(spacing: Space.sm) {
          Icon("ic_disease", size: 20, tinted: true).foregroundStyle(mutedInk)
          Text(s.r("feedback_sheet_we_thought")).appFont(.bodySmall).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(predicted).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(1)
        }
        .padding(Space.md)
        .background(
          tone("surface_container_low"),
          in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
        )
      }
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(s.r("feedback_sheet_actual_label")).appFont(.title).foregroundStyle(ink)
        ChipFlow(spacing: Space.sm) {
          ForEach(FeedbackFlow.choices, id: \.self) { key in
            FilterChip(s.r(FeedbackFlow.classLabel(key)), selected: choice == key) {
              choice = key
            }
            .accessibilityIdentifier("correct." + key)
          }
        }
      }
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(s.r("feedback_sheet_reason_label")).appFont(.title).foregroundStyle(ink)
        ChipFlow(spacing: Space.sm) {
          ForEach(FeedbackFlow.reasons, id: \.key) { item in
            FilterChip(s.r(FeedbackFlow.reasonLabel(item.key)), selected: reason == item.key) {
              reason = reason == item.key ? nil : item.key
            }
          }
        }
      }
    } buttons: {
      HStack(spacing: Space.sm) {
        Button(s.r("cancel")) { dismiss() }.appButton(.outlined, fullWidth: true)
        Button {
          if let choice {
            send(choice, reason)
            dismiss()
          }
        } label: {
          Text(s.r("feedback_send"))
        }
        .appButton(.filled, fullWidth: true)
        .disabled(choice == nil)
        .accessibilityIdentifier("correctionSend")
      }
    }
  }
}
