import SwiftUI

// The treatment step row (detail_treatment_step_row), shared with the care calendar, and the
// plant's schedule sheet opened from More, Reminders.

/// A step of a treatment course: the glyph (a green check when done, the disease mark in red
/// for the current or an overdue step, muted for later ones), the step and its date line.
/// A tap ticks it off or back on.
struct TreatmentRow: View {
  @EnvironmentObject var s: Store
  let plantID: UUID
  let step: Treatment.Step

  init(plantID: UUID, step: Treatment.Step) {
    self.plantID = plantID
    self.step = step
  }

  var body: some View {
    let course = s.garden.plant(plantID)?.treatment
    let state = course?.state(of: step) ?? .due
    let current = course.flatMap { c in c.currentIndex.map { c.steps[$0].id } } == step.id
    Button {
      s.update { $0.toggle(step, for: plantID) }
      s.scheduleCare(plantID)
    } label: {
      HStack(alignment: .top, spacing: Space.md) {
        Icon(step.done ? "ic_check" : "ic_disease", size: 22)
          .foregroundStyle(glyphTone(state, current: current))
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(step.text).appFont(.body).foregroundStyle(ink).multilineTextAlignment(.leading)
          Text(line(state)).appFont(.caption)
            .foregroundStyle(state == .overdue ? tone("disease_red") : ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(Text(line(state)))
  }

  private func glyphTone(_ state: Treatment.StepState, current: Bool) -> Color {
    switch state {
    case .done: return tone("healthy_green")
    case .overdue: return tone("disease_red")
    case .due: return current ? tone("disease_red") : mutedInk
    }
  }

  private func line(_ state: Treatment.StepState) -> String {
    switch state {
    case .done: return s.r("treatment_step_done", s.relativeDay(step.doneAt ?? step.date))
    case .overdue: return s.r("treatment_step_overdue", s.relativeDay(step.date))
    case .due: return s.r("treatment_step_due", s.relativeDay(step.date))
    }
  }
}
