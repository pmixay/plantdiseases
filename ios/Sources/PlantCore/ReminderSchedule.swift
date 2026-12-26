import Foundation

// The reminder list and editor of Android's ReminderScheduleSheet, over the phone's model:
// watering and feeding live on the Plant (interval, time, last care, a notification switch).
// Every other reminder is a CareReminder. The list shows all of them as Android
// shows its reminder rows, enabled ones first.

/// One row of the reminder list (Android item_reminder_row).
struct ReminderRow: Identifiable, Equatable {
  enum Source: Equatable {
    case watering
    case feeding
    case custom(UUID)
  }

  let source: Source
  /// The preset key whose icon the row shows.
  let icon: String
  /// The preset type: its name stands in when `label` is nil.
  let type: String
  /// The reminder's own non-blank name.
  let label: String?
  let description: String?
  let interval: Int
  let hour: Int
  let minute: Int
  let enabled: Bool

  var id: String {
    switch source {
    case .watering: return ReminderPresets.watering
    case .feeding: return ReminderPresets.fertilize
    case .custom(let id): return id.uuidString
    }
  }

  /// Watering and feeding keep their own name.
  var isPlantCare: Bool { source == .watering || source == .feeding }
}

extension Plant {
  /// The rows of the reminder list: enabled first, then watering, feeding and the plant's own
  /// reminders in the order they were added (Android sorts by enabled, then by row id).
  var reminderRows: [ReminderRow] {
    var rows = [
      ReminderRow(
        source: .watering, icon: ReminderPresets.watering, type: ReminderPresets.watering,
        label: nil, description: nil, interval: interval, hour: wateringHour ?? 9, minute: wateringMinute ?? 0,
        enabled: wateringReminder == true)
    ]
    if feeds {
      rows.append(
        ReminderRow(
          source: .feeding, icon: ReminderPresets.fertilize, type: ReminderPresets.fertilize,
          label: nil, description: nil, interval: fertilizeInterval ?? 14,
          hour: feedingHour ?? 9, minute: feedingMinute ?? 0,
          enabled: feedingReminder == true))
    }
    for item in reminders ?? [] {
      let name = item.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let note = item.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      rows.append(
        ReminderRow(
          source: .custom(item.id), icon: item.iconKey, type: item.type,
          label: name.isEmpty ? nil : name, description: note.isEmpty ? nil : note,
          interval: item.interval, hour: item.hour, minute: item.minute,
          enabled: item.enabled && item.notify))
    }
    return rows.filter(\.enabled) + rows.filter { !$0.enabled }
  }

  /// The row's switch. Turning a reminder on counts its cadence from `now`, as Android
  /// re-anchors a reminder it enables.
  mutating func setReminder(_ source: ReminderRow.Source, enabled: Bool, now: Date = Date()) {
    switch source {
    case .watering:
      wateringReminder = enabled
      if !enabled { snoozes?[ReminderPresets.watering] = nil }
    case .feeding:
      feedingReminder = enabled
      if !enabled { snoozes?[ReminderPresets.fertilize] = nil }
    case .custom(let id):
      guard let i = reminders?.firstIndex(where: { $0.id == id }) else { return }
      reminders?[i].enabled = enabled
      snoozes?[id.uuidString] = nil
      if enabled {
        reminders?[i].notify = true
        reminders?[i].anchor = now
      }
    }
  }

  /// Removes one of the plant's own reminders. Watering and feeding cannot be deleted.
  mutating func deleteReminder(_ source: ReminderRow.Source) {
    if case .custom(let id) = source {
      reminders?.removeAll { $0.id == id }
      snoozes?[id.uuidString] = nil
    }
  }

  /// Saves the editor's draft: an edit of `source`, or a new reminder when it is nil. A new
  /// reminder of a type the plant already has once (watering, feeding, a health check)
  /// merges into that one, as Android keeps one row per legacy type.
  mutating func save(_ draft: ReminderDraft, editing source: ReminderRow.Source?, now: Date = Date()) {
    var target = source
    if target == nil {
      switch draft.icon {
      case ReminderPresets.watering:
        target = .watering
        wateringReminder = true
      case ReminderPresets.fertilize:
        target = .feeding
        feedingReminder = true
      case ReminderPresets.check:
        if let check = reminders?.first(where: { $0.type == ReminderPresets.check }) {
          target = .custom(check.id)
        }
      default: break
      }
    }

    let days = min(max(draft.interval, ReminderDraft.intervals.lowerBound), ReminderDraft.intervals.upperBound)
    switch target {
    case .watering?:
      interval = days
      wateringHour = draft.hour
      wateringMinute = draft.minute
    case .feeding?:
      fertilizeInterval = days
      feedingHour = draft.hour
      feedingMinute = draft.minute
      lastFed = lastFed ?? now
    case .custom(let id)?:
      guard let i = reminders?.firstIndex(where: { $0.id == id }), var item = reminders?[i] else {
        return
      }
      draft.apply(to: &item, now: now)
      snoozes?[id.uuidString] = nil
      reminders?[i] = item
    case nil:
      var item = CareReminder(type: draft.icon)
      draft.apply(to: &item, now: now)
      reminders = (reminders ?? []) + [item]
    }
  }
}

/// The reminder editor's fields (Android dialog_reminder_editor): a name, an optional
/// description, a preset icon, every 1 to 30 days, at an hour and a quarter of an hour.
struct ReminderDraft: Equatable {
  static let intervals = 1...30
  static let minutes = [0, 15, 30, 45]

  var name: String
  var description: String
  /// The selected preset key. For a new reminder it also becomes the reminder's type.
  private(set) var icon: String
  var interval: Int
  var hour: Int
  /// 0 to 3: the minute is `slot * 15`.
  var slot: Int
  /// The preset name the name field was last filled with, so picking another preset keeps
  /// filling it without overwriting a name the person typed.
  private(set) var presetLabel: String?

  var minute: Int { slot * 15 }

  /// `label` gives a preset key's display name (Android's preset label strings).
  init(row: ReminderRow?, description existing: String? = nil, label: (String) -> String) {
    if let row {
      icon = row.icon
      name = row.label ?? label(row.type)
      description = existing ?? row.description ?? ""
      interval = min(max(row.interval, ReminderDraft.intervals.lowerBound), ReminderDraft.intervals.upperBound)
      hour = min(max(row.hour, 0), 23)
      slot = min(max(row.minute / 15, 0), 3)
      presetLabel = nil
    } else {
      icon = ReminderPresets.custom
      let text = label(ReminderPresets.custom)
      name = text
      description = ""
      interval = 7
      hour = 9
      slot = 0
      presetLabel = text
    }
  }

  /// A tap on a preset icon: select it, and fill the name when it is empty or still the
  /// last preset name.
  mutating func pick(_ key: String, label: String) {
    icon = key
    let current = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if current.isEmpty || current == presetLabel {
      name = label
      presetLabel = label
    }
  }

  var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  var isValid: Bool { !trimmedName.isEmpty }

  /// Writes the draft into a reminder. Editing never rewrites the type; saving an enabled
  /// reminder counts its cadence from `now`, as Android re-anchors it.
  func apply(to item: inout CareReminder, now: Date) {
    item.label = trimmedName
    let note = description.trimmingCharacters(in: .whitespacesAndNewlines)
    item.note = note.isEmpty ? nil : note
    item.icon = icon
    item.interval = min(max(interval, ReminderDraft.intervals.lowerBound), ReminderDraft.intervals.upperBound)
    item.hour = min(max(hour, 0), 23)
    item.minute = min(max(slot, 0), 3) * 15
    if item.enabled { item.anchor = now }
  }
}
