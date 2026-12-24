import SwiftUI

/// Android's reminder composer (dialog_reminder_editor.xml in ReminderScheduleSheet) as a
/// form sheet: the name, an optional description, the preset icons, "Every N days" with a
/// wheel of 1 to 30, "At HH:MM" with an hour wheel and a quarter-hour wheel, and Delete for an
/// existing reminder. Watering and feeding run at the phone's fixed 9:00 under their own
/// name, so for them only the interval can change.
struct ReminderEditorSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let row: ReminderRow?
  let save: (ReminderDraft) -> Bool
  /// Nil hides Delete (a new reminder, watering, feeding).
  let delete: (() -> Bool)?
  @State private var draft: ReminderDraft
  @State private var nameError: String?

  /// `label` names a preset key in the app's language (`Store.careReminderName`).
  init(
    row: ReminderRow?, description: String? = nil, label: (String) -> String,
    save: @escaping (ReminderDraft) -> Bool, delete: (() -> Bool)? = nil
  ) {
    self.row = row
    self.save = save
    self.delete = delete
    _draft = State(initialValue: ReminderDraft(row: row, description: description, label: label))
  }

  private var plantCare: Bool { row?.isPlantCare == true }

  var body: some View {
    FormSheet(
      row == nil ? s.r("reminder_new_title") : s.r("reminder_edit_title"),
      confirm: s.r("save"),
      cancel: { dismiss() },
      done: confirm
    ) {
      OutlinedField(
        label: s.r("reminder_name"), text: $draft.name, error: nameError, identifier: "reminderName"
      )
      .disabled(plantCare)
      if !plantCare {
        OutlinedField(
          label: s.r("reminder_description"), text: $draft.description, multiline: true,
          identifier: "reminderDescription")
        Text(s.r("reminder_icon_label"))
          .appFont(size: TextSize.caption, weight: .medium)
          .tracking(0.06 * TextSize.caption).textCase(.uppercase)
          .foregroundStyle(ink)
        icons
      }
      intervalRow
      timeRow
      if let delete {
        Button {
          if delete() { dismiss() }
        } label: {
          Text(s.r("reminder_delete"))
        }
        .appButton(.dangerOutlined, fullWidth: true)
        .accessibilityIdentifier("reminderDelete")
      }
    }
    .onChange(of: draft.name) { _, _ in nameError = nil }
  }

  /// One 44pt circle per preset (`bg_icon_circle`, ringed in `primary` when selected),
  /// in a row that scrolls sideways so all twelve stay reachable.
  private var icons: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(ReminderPresets.all, id: \.key) { preset in
          let selected = draft.icon == preset.key
          Button {
            draft.pick(preset.key, label: s.careReminderName(preset.key))
          } label: {
            careReminderIcon(preset.key, size: 22).foregroundStyle(tone("primary"))
              .frame(width: 44, height: 44)
              .background(tone("icon_bg"), in: Circle())
              .overlay(Circle().strokeBorder(selected ? tone("primary") : Color.clear, lineWidth: Stroke.focus))
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(s.careReminderName(preset.key)))
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      .padding(.vertical, Space.xs)
    }
  }

  private var intervalRow: some View {
    HStack(spacing: 0) {
      Text(s.r("reminder_every_days", draft.interval)).appFont(.bodySmall).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
      wheel(selection: $draft.interval, values: Array(ReminderDraft.intervals), width: 80) {
        String($0)
      }
      .accessibilityLabel(Text(s.t("Interval in days", "Интервал в днях")))
    }
  }

  @ViewBuilder private var timeRow: some View {
    HStack(spacing: 0) {
      Text(s.r("reminder_at_time", draft.hour, draft.minute)).appFont(.bodySmall)
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
      if !plantCare {
        wheel(selection: $draft.hour, values: Array(0...23), width: 70) {
          String(format: "%02d", $0)
        }
        .accessibilityLabel(Text(s.t("Hour", "Часы")))
        Text(":").appFont(size: 18).foregroundStyle(ink).padding(.horizontal, Space.xs)
        wheel(selection: $draft.slot, values: Array(0...3), width: 70) {
          String(format: "%02d", ReminderDraft.minutes[$0])
        }
        .accessibilityLabel(Text(s.t("Minute", "Минуты")))
      }
    }
  }

  /// Android's NumberPicker: a wheel of values.
  private func wheel(
    selection: Binding<Int>, values: [Int], width: CGFloat, text: @escaping (Int) -> String
  ) -> some View {
    Picker("", selection: selection) {
      ForEach(values, id: \.self) { value in
        Text(text(value)).appFont(.body).foregroundStyle(ink).tag(value)
      }
    }
    .pickerStyle(.wheel)
    .labelsHidden()
    .frame(width: width, height: 110)
    .clipped()
  }

  private func confirm() {
    guard draft.isValid else {
      nameError = s.r("reminder_name_required")
      return
    }
    if save(draft) { dismiss() }
  }
}
