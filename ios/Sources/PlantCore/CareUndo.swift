import Foundation

// Marking a task of the care day done, and taking it back (Android CareDayActivity's
// checkbox and its "Undo" snackbar action). The phone keeps care as anchors on the plant, so
// the undo point is the plant's care state just before the change.

/// The care state of one plant before a task was marked done.
struct CareUndo: Equatable {
  let plantID: UUID
  let lastWatered: Date
  let lastFed: Date?
  /// The anchors of the plant's own reminders, by reminder id.
  let anchors: [UUID: Date]
  let log: [CareEvent]?
  let snoozes: [String: CareSnooze]?
  /// The done flags of the treatment steps, by step id.
  let steps: [UUID: Bool]
}

extension Garden {
  /// The plant's care state now, to restore with `restore(_:)`.
  func undoPoint(_ plantID: UUID) -> CareUndo? {
    guard let plant = plant(plantID) else { return nil }
    var anchors = [UUID: Date]()
    for item in plant.reminders ?? [] { anchors[item.id] = item.anchor }
    var steps = [UUID: Bool]()
    for step in plant.treatment?.steps ?? [] { steps[step.id] = step.done }
    return CareUndo(
      plantID: plantID, lastWatered: plant.lastWatered, lastFed: plant.lastFed, anchors: anchors,
      log: plant.log, snoozes: plant.snoozes, steps: steps)
  }

  /// Puts the care state back. Reminders and steps added or removed since are left alone.
  mutating func restore(_ undo: CareUndo) {
    guard let i = plants.firstIndex(where: { $0.id == undo.plantID }) else { return }
    plants[i].lastWatered = undo.lastWatered
    plants[i].lastFed = undo.lastFed
    plants[i].log = undo.log
    plants[i].snoozes = undo.snoozes
    if var list = plants[i].reminders {
      for j in list.indices {
        if let anchor = undo.anchors[list[j].id] { list[j].anchor = anchor }
      }
      plants[i].reminders = list
    }
    if var course = plants[i].treatment {
      for j in course.steps.indices {
        if let done = undo.steps[course.steps[j].id] { course.steps[j].done = done }
      }
      plants[i].treatment = course
    }
  }

  /// Marks a treatment step done (never back to open: the checkbox of a done row is
  /// locked, as on Android).
  mutating func finish(step: UUID, of plantID: UUID) {
    guard let i = plants.firstIndex(where: { $0.id == plantID }),
      let j = plants[i].treatment?.steps.firstIndex(where: { $0.id == step })
    else { return }
    plants[i].treatment?.steps[j].done = true
  }

  /// Marks one open row of the day done and returns the state to undo it with, or nil when
  /// nothing changed (the row was done already or its plant is gone).
  mutating func complete(_ entry: CareDay.Entry, at date: Date = Date()) -> CareUndo? {
    guard !entry.done, let undo = undoPoint(entry.plant.id) else { return nil }
    switch entry.kind {
    case .job(let item):
      // A notification may have completed the row while its detail screen was open.
      guard let original = entry.plant.careJobs().first(where: { $0.id == item }),
        let current = plant(entry.plant.id)?.careJobs().first(where: { $0.id == item }),
        current.enabled, original.anchor == current.anchor
      else { return nil }
      complete(job: item, of: entry.plant.id, at: date)
    case .step(let id):
      if plant(entry.plant.id)?.treatment?.steps.first(where: { $0.id == id })?.done == true {
        return nil
      }
      finish(step: id, of: entry.plant.id)
    }
    return undo
  }
}
