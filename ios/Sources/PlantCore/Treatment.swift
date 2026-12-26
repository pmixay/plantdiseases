import Foundation

// Android TreatmentPlanFactory schedules each action at noon, three days apart.
// Checkpoints have their own dates and never displace the treatment actions.
struct Treatment: Codable {
  struct Step: Codable, Identifiable {
    var id = UUID()
    let text: String
    let date: Date
    var done = false
    /// When the step was ticked; optional so a file written before it was kept still decodes.
    var doneAt: Date?
  }
  let source: UUID
  var steps: [Step]
  var active: Bool { steps.contains { !$0.done } }

  init?(_ plan: Plan, source: UUID, started: Date = Date(), calendar: Calendar = .current) {
    let actions = (plan.treatment ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !actions.isEmpty,
      let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: started)
    else { return nil }
    self.source = source
    var drafts = actions.enumerated().map { ($0.offset * 3, $0.element) }
    for checkpoint in plan.checkpoints ?? [] {
      let text = checkpoint.check.trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty { drafts.append((max(0, checkpoint.day), text)) }
    }
    steps = []
    for (day, text) in drafts.sorted(by: { $0.0 < $1.0 }) {
      guard let date = calendar.date(byAdding: .day, value: day, to: noon) else { return nil }
      steps.append(Step(text: text, date: date))
    }
  }
}

extension Garden {
  mutating func toggle(_ step: Treatment.Step, for plantID: UUID, now: Date = Date()) {
    guard let index = plants.firstIndex(where: { $0.id == plantID }),
      let row = plants[index].treatment?.steps.firstIndex(where: { $0.id == step.id })
    else { return }
    plants[index].treatment?.steps[row].done.toggle()
    let done = plants[index].treatment?.steps[row].done == true
    plants[index].treatment?.steps[row].doneAt = done ? now : nil
  }
}

extension Treatment {
  enum StepState { case done, overdue, due }

  var doneCount: Int { steps.filter(\.done).count }

  /// Index of the first open step: the one to do now. Nil when everything is done.
  var currentIndex: Int? { steps.firstIndex { !$0.done } }

  /// "Step 2 of 5": the current step, or the last one when the course is finished.
  func position(russian: Bool) -> String {
    let number = (currentIndex ?? max(0, steps.count - 1)) + 1
    return russian ? "Шаг \(number) из \(steps.count)" : "Step \(number) of \(steps.count)"
  }

  func finishedText(russian: Bool) -> String {
    russian
      ? "Лечение завершено: \(doneCount) из \(steps.count) шагов. Отсканируйте растение, чтобы подтвердить выздоровление"
      : "Treatment finished: \(doneCount) of \(steps.count) steps. Scan again to confirm recovery"
  }

  func state(of step: Step, now: Date = Date()) -> StepState {
    if step.done { return .done }
    return step.date <= now ? .overdue : .due
  }
}
