import SwiftUI

/// One task (Android CareTaskActivity, activity_care_task.xml): the task's name and time in
/// the bar, the plant chip (with "Step N of M, disease" for a treatment step), the
/// description, when it was last done, and a "Done" button. Sections without content stay
/// hidden, as on Android. The phone keeps no products, conditions or bullet lists for a
/// step, so those sections never appear here.
struct CareTaskView: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let entry: CareDay.Entry
  @State private var finished = false

  private var plant: Plant? { s.garden.plant(entry.plant.id) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        plantChip
        if let text = descriptionText {
          section(s.r("task_description")) {
            Text(text).appFont(.body).foregroundStyle(ink).lineSpacing(3)
          }
        }
        if let last = lastDone {
          section(s.r("task_history")) {
            Text(s.r("task_last_done", relative(last))).appFont(.bodySmall).foregroundStyle(ink)
          }
        }
        Button(action: markDone) {
          ButtonLabel(s.r("task_mark_done"), icon: "ic_check")
        }
        .appButton(.filled, fullWidth: true)
        .disabled(!canComplete)
        .padding(.top, Space.xl2)
        .accessibilityIdentifier("careTaskDone")
      }
      .padding(.horizontal, Space.gutter)
      .padding(.top, Space.lg).padding(.bottom, Space.xl3)
    }
    .navigationTitle(typeLabel)
    .pushedPage()
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 0) {
          Text(typeLabel).appFont(.toolbar).foregroundStyle(ink).lineLimit(1)
          Text(s.careTime(entry.due)).appFont(.bodySmall).foregroundStyle(ink).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
      }
    }
    .pageBackground()
  }

  // MARK: Content

  /// "Treatment" for a step; otherwise the reminder's own name or its preset name.
  private var typeLabel: String {
    if case .step = entry.kind { return s.r("task_type_treatment") }
    return entry.label ?? s.careReminderName(entry.type)
  }

  private var step: Treatment.Step? {
    guard case .step(let id) = entry.kind else { return nil }
    return plant?.treatment?.steps.first { $0.id == id }
  }

  private var reminder: CareReminder? {
    guard case .job(let item) = entry.kind else { return nil }
    return plant?.reminders?.first { $0.id.uuidString == item }
  }

  /// A step's text, or a reminder's description.
  private var descriptionText: String? {
    let text: String
    if let step {
      text = step.text
    } else {
      text = reminder?.note ?? ""
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// When this job was last done (the care log); a step keeps no time of completion.
  private var lastDone: Date? {
    guard case .job(let item) = entry.kind else { return nil }
    return plant?.lastDone(item)
  }

  /// "Step 2 of 5, Leaf spot" for a treatment step.
  private var stepLine: String? {
    guard let step, let course = plant?.treatment,
      let index = course.steps.firstIndex(where: { $0.id == step.id })
    else { return nil }
    let line = s.r("treatment_step_of", index + 1, course.steps.count)
    guard let scan = s.garden.scans.first(where: { $0.id == course.source }) else { return line }
    return line + ", " + scan.result.title(s.russian)
  }

  private var canComplete: Bool {
    if finished || entry.done || plant == nil { return false }
    if let step { return !step.done }
    return true
  }

  // MARK: Pieces

  /// The plant chip: the plant's newest photo (or the garden icon), its name, the step line.
  private var plantChip: some View {
    HStack(spacing: Space.md) {
      thumb
      VStack(alignment: .leading, spacing: 0) {
        Text(plant?.name ?? entry.plant.name)
          .appFont(size: 15, weight: .medium).foregroundStyle(ink)
        if let stepLine {
          Text(stepLine).appFont(.bodySmall).foregroundStyle(ink)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(Space.md)
    .background(tone("icon_bg"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
  }

  @ViewBuilder private var thumb: some View {
    let photo = s.garden.scans(of: entry.plant.id).first.flatMap { s.image($0) }
    if let photo {
      Image(uiImage: photo).resizable().scaledToFill()
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .accessibilityHidden(true)
    } else {
      Icon("ic_garden", size: 24).foregroundStyle(tone("primary"))
        .frame(width: 44, height: 44)
        .background(tone("icon_bg"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
  }

  /// A section: its title in Material's LabelLarge (14 medium), then the content.
  private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(title).appFont(.bodyMedium).foregroundStyle(ink).accessibilityAddTraits(.isHeader)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Space.lg)
  }

  /// "today", "yesterday", "3 days ago" in the app's language, by whole calendar days
  /// (DateUtils.getRelativeTimeSpanString with day resolution).
  private func relative(_ date: Date) -> String {
    let days = CareText.daysSince(date)
    let format = RelativeDateTimeFormatter()
    format.locale = Locale(identifier: s.locale)
    format.dateTimeStyle = .named
    format.unitsStyle = .full
    return format.localizedString(from: DateComponents(day: -max(0, days)))
  }

  private func markDone() {
    guard canComplete else { return }
    finished = true
    var point: CareUndo?
    if s.update({ garden in point = garden.complete(entry) }), let point {
      s.scheduleCare(point.plantID)
    }
    dismiss()
  }
}
