import Foundation

/// What one calendar day holds: the open care jobs (watering, feeding, the other reminders),
/// the treatment steps and what was finished that day. Built on `CareQueue`, so a plant's
/// recurring care follows Android's occurrence rules (CareRepository.day / today): the first
/// occurrence lies one interval after the last care, the next one interval later, and today
/// also lists the latest occurrence that was missed on an earlier day.
struct CareDay {
  enum State { case empty, overdue, pending, done }

  /// An open recurring job on this day.
  struct Job: Identifiable {
    let plant: Plant
    /// `CareQueue.Reminder.id`: "watering", "fertilize" or a reminder's UUID string.
    let item: String
    let type: String
    let title: String
    let due: Date
    let overdue: Bool
    var id: String { plant.id.uuidString + "/" + item + "/" + String(Int(due.timeIntervalSince1970)) }
  }

  /// A finished job of this day.
  struct Finished: Identifiable {
    let plant: Plant
    let item: String
    let type: String
    let title: String
    let at: Date
    var id: String { plant.id.uuidString + "/" + item + "/" + String(Int(at.timeIntervalSince1970)) }
  }

  /// One row of the day screen (Android item_care_task): a recurring job or a treatment step,
  /// open or done.
  struct Entry: Identifiable {
    enum Kind: Equatable {
      /// A recurring job by its `CareQueue.Reminder.id`.
      case job(String)
      /// A treatment step by its id.
      case step(UUID)
    }
    let kind: Kind
    let plant: Plant
    /// A reminder preset key, or "treatment" for a treatment step.
    let type: String
    /// The reminder's own name or the step's text. Nil means the row shows the preset name
    /// of `type` (Android: a missing label falls back to the preset label).
    let label: String?
    let due: Date
    let done: Bool
    var id: String {
      let key: String
      switch kind {
      case .job(let item): key = item
      case .step(let step): key = step.uuidString
      }
      return plant.id.uuidString + "/" + key + "/" + String(Int(due.timeIntervalSince1970))
        + (done ? "/done" : "")
    }
  }

  let jobs: [Job]
  let finished: [Finished]
  let checks: [(plant: Plant, step: Treatment.Step)]
  let state: State
  /// Open work due before this day, listed on today only (Android's "Overdue" header).
  let overdueEntries: [Entry]
  /// Open work due on this day, by time then plant name.
  let pendingEntries: [Entry]
  /// Work finished on this day, by time.
  let doneEntries: [Entry]

  /// The plants with open watering on this day.
  var watering: [Plant] { jobs.filter { $0.item == ReminderPresets.watering }.map(\.plant) }
  var feeding: [Plant] { jobs.filter { $0.item == ReminderPresets.fertilize }.map(\.plant) }
  /// Open work of any kind.
  var openCount: Int { jobs.count + checks.filter { !$0.step.done }.count }

  init(
    _ garden: Garden, date: Date, today: Date = Date(), calendar: Calendar = .current,
    russian: Bool = false
  ) {
    let day = calendar.startOfDay(for: date)
    let dayKey = CareQueue.epochDay(of: day, calendar: calendar)
    let todayKey = CareQueue.epochDay(of: today, calendar: calendar)
    let nextDay = CareQueue.dayStart(dayKey + 1, calendar: calendar)
    let now = calendar.startOfDay(for: today)
    var open = [Job]()
    var closed = [Finished]()
    var tasks = [(Plant, Treatment.Step)]()
    var overdue = false
    var late = [Entry]()
    var pending = [Entry]()
    var done = [Entry]()
    for plant in garden.plants {
      let custom = Dictionary(
        (plant.reminders ?? []).map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
      func label(_ item: String) -> String? {
        guard let reminder = custom[item] else { return nil }
        let text = reminder.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
      }
      for job in plant.careJobs(russian: russian) where job.enabled {
        // Today lists one current occurrence per job: the latest one due by the end of the
        // day, even when it fell due on an earlier day (CareRepository.today).
        let hit: CareQueue.Occurrence?
        if dayKey == todayKey {
          hit = CareQueue.latestOccurrence(before: nextDay, job, calendar: calendar)
        } else {
          hit = CareQueue.project([job], from: day, to: nextDay, calendar: calendar).first
        }
        guard let hit else { continue }
        let isLate = hit.dueAt <= today
        open.append(
          Job(
            plant: plant, item: job.id, type: job.type, title: job.title, due: hit.dueAt,
            overdue: isLate))
        if isLate { overdue = true }
        let entry = Entry(
          kind: .job(job.id), plant: plant, type: job.type, label: label(job.id), due: hit.dueAt,
          done: false)
        if hit.dueAt < day { late.append(entry) } else { pending.append(entry) }
      }
      let titles = Dictionary(
        plant.careJobs(russian: russian).map { ($0.id, ($0.type, $0.title)) },
        uniquingKeysWith: { first, _ in first })
      for event in plant.careLog
      where CareQueue.epochDay(of: event.at, calendar: calendar) == dayKey {
        let named = titles[event.item]
        closed.append(
          Finished(
            plant: plant, item: event.item, type: named?.0 ?? ReminderPresets.custom,
            title: named?.1 ?? "", at: event.at))
        done.append(
          Entry(
            kind: .job(event.item), plant: plant, type: named?.0 ?? ReminderPresets.custom,
            label: label(event.item), due: event.at, done: true))
      }
      for step in plant.treatment?.steps ?? [] {
        let due = calendar.startOfDay(for: step.date)
        if due == day || (day == now && due < now && !step.done) {
          tasks.append((plant, step))
          if !step.done && due < now { overdue = true }
        }
        let entry = Entry(
          kind: .step(step.id), plant: plant, type: "treatment", label: step.text, due: step.date,
          done: step.done)
        if step.done {
          if due == day { done.append(entry) }
        } else if due == day {
          pending.append(entry)
        } else if day == now && due < now {
          late.append(entry)
        }
      }
    }
    jobs = open.sorted { ($0.due, $0.plant.name) < ($1.due, $1.plant.name) }
    finished = closed.sorted { $0.at < $1.at }
    checks = tasks
    overdueEntries = late.sorted { $0.due < $1.due }
    pendingEntries = pending.sorted { ($0.due, $0.plant.name) < ($1.due, $1.plant.name) }
    doneEntries = done.sorted { $0.due < $1.due }
    if overdue {
      state = .overdue
    } else if !open.isEmpty || tasks.contains(where: { !$0.1.done }) {
      state = .pending
    } else {
      state = tasks.isEmpty && closed.isEmpty ? .empty : .done
    }
  }

  /// Open work on this day: the day screen's subtitle count (overdue plus pending).
  var entryCount: Int { overdueEntries.count + pendingEntries.count }
}
