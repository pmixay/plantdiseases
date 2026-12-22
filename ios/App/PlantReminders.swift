import SwiftUI
import UserNotifications

// Notifications beyond the watering one that `PlantApp.swift` schedules: feeding and the
// plant's own reminders, worded as Android's PlantReminderWorker words them. Nothing is
// scheduled in demo mode, and a plant that is gone leaves no request behind.

extension Store {
  /// Reschedules every notification of a plant: watering, feeding and custom reminders.
  /// Call it after anything that changes a plant's care, and after deleting it.
  func scheduleCare(_ id: UUID) {
    scheduleWatering(id)
    scheduleExtras(id)
  }

  private func scheduleExtras(_ id: UUID) {
    guard !demo else { return }
    let center = UNUserNotificationCenter.current()
    let prefix = Plant.noticePrefix(id)
    let notices = garden.plant(id)?.careNotices(russian: russian) ?? []
    let texts = notices.map { careNoticeText($0) }
    Task {
      let pending = await center.pendingNotificationRequests()
      center.removePendingNotificationRequests(
        withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
      guard !notices.isEmpty else { return }
      do {
        guard try await center.requestAuthorization(options: [.alert, .sound]) else {
          throw APIError.unavailable
        }
        for (notice, text) in zip(notices, texts) {
          let content = UNMutableNotificationContent()
          content.title = text.title
          content.body = text.body
          content.sound = .default
          let parts = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: notice.date)
          let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
          try await center.add(
            UNNotificationRequest(identifier: notice.id, content: content, trigger: trigger))
        }
      } catch {
        update { g in
          guard let i = g.plants.firstIndex(where: { $0.id == id }) else { return }
          g.plants[i].feedingReminder = false
          for j in (g.plants[i].reminders ?? []).indices { g.plants[i].reminders?[j].notify = false }
        }
        message = r("reminder_notifications_permission")
      }
    }
  }

  /// Android's wording: a reminder with its own name is "Name - Plant", the legacy types
  /// have their own sentence; the body is the description, or the reminder's name.
  private func careNoticeText(_ notice: CareNotice) -> (title: String, body: String) {
    let plant = notice.title
    let name = notice.label ?? careReminderName(notice.type)
    let title: String
    if let label = notice.label {
      title = r("reminder_notif_generic", label, plant)
    } else {
      switch notice.type {
      case "watering": title = r("reminder_notif_watering", plant)
      case "check": title = r("reminder_notif_check", plant)
      case "fertilize": title = r("reminder_notif_fertilize", plant)
      default: title = r("reminder_notif_generic", name, plant)
      }
    }
    return (title, notice.note ?? name)
  }
}

/// Android's ReminderScheduleSheet as an iPhone sheet: the header with the care icon and the
/// plant's name, the subtitle, the reminder rows and "Add reminder". Every change is saved
/// at once and the plant's notifications are scheduled again. Present it with `.sheet`.
struct ReminderScheduleSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let plantID: UUID
  @State private var message: String?

  var body: some View {
    Group {
      if let plant = s.garden.plant(plantID) {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            header(plant)
            Text(s.r("reminder_subtitle")).appFont(.bodySmall).foregroundStyle(ink)
              .padding(.horizontal, Space.xl).padding(.top, Space.md).padding(.bottom, Space.xxs)
            ReminderList(plant: plant, write: write, saved: { text in message = text })
              .padding(.horizontal, Space.lg).padding(.top, Space.sm)
          }
        }
      } else {
        Color.clear.onAppear { dismiss() }
      }
    }
    .background(tone("background"))
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .sheetMessages()
    .snackbar($message)
  }

  private func header(_ plant: Plant) -> some View {
    HStack(spacing: Space.md) {
      IconBadge(icon: "ic_care", size: 48, iconSize: 26)
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("reminders")).appFont(size: TextSize.title, weight: .medium).foregroundStyle(ink)
          .accessibilityAddTraits(.isHeader)
        Text(plant.name).appFont(.body).foregroundStyle(ink)
      }
      Spacer(minLength: 0)
    }
    .padding(Space.xl)
    .padding(.horizontal, Space.lg)
    .padding(.top, Space.sm)
  }

  private func write(_ next: Plant) -> Bool {
    guard s.update({ garden in
      if let i = garden.plants.firstIndex(where: { $0.id == plantID }) { garden.plants[i] = next }
    }) else { return false }
    s.scheduleCare(plantID)
    return true
  }
}

/// The reminder rows, the empty note and the "Add reminder" button, with the editor sheet.
/// `saved` gets Android's confirmation ("Reminder saved", "Reminder deleted").
struct ReminderList: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  let write: (Plant) -> Bool
  let saved: (String) -> Void
  @State private var editing: ReminderEditTarget?

  var body: some View {
    let rows = plant.reminderRows
    VStack(spacing: 0) {
      VStack(spacing: Space.sm) {
        ForEach(rows) { row in
          ReminderRowView(
            row: row,
            enabled: Binding(
              get: { row.enabled },
              set: { on in
                var next = plant
                next.setReminder(row.source, enabled: on)
                _ = write(next)
              }),
            open: { editing = ReminderEditTarget(row: row) })
        }
      }
      if rows.isEmpty {
        Text(s.r("reminder_empty_list")).appFont(.body).foregroundStyle(ink)
          .multilineTextAlignment(.center).frame(maxWidth: .infinity)
          .padding(.vertical, Space.xl)
      }
      Button {
        editing = ReminderEditTarget(row: nil)
      } label: {
        ButtonLabel(s.r("reminder_add"), icon: "ic_bell").frame(minHeight: 52)
      }
      .appButton(.filled, fullWidth: true)
      .padding(.top, Space.md).padding(.bottom, Space.xl2)
      .accessibilityIdentifier("reminderAdd")
    }
    .sheet(item: $editing) { target in
      ReminderEditorSheet(
        row: target.row,
        description: target.row.flatMap { reminderNote($0) },
        label: { key in s.careReminderName(key) },
        save: { draft in
          var next = plant
          next.save(draft, editing: target.row?.source)
          guard write(next) else { return false }
          saved(s.r("reminder_saved"))
          return true
        },
        delete: deleteAction(target.row))
    }
  }

  private func reminderNote(_ row: ReminderRow) -> String? {
    guard case .custom(let id) = row.source else { return nil }
    return plant.reminders?.first { $0.id == id }?.note
  }

  private func deleteAction(_ row: ReminderRow?) -> (() -> Bool)? {
    guard let row, !row.isPlantCare else { return nil }
    return {
      var next = plant
      next.deleteReminder(row.source)
      guard write(next) else { return false }
      saved(s.r("reminder_deleted"))
      return true
    }
  }
}

/// What the editor sheet opens on: a row, or nil for a new reminder.
struct ReminderEditTarget: Identifiable {
  let id = UUID()
  let row: ReminderRow?
}

/// One reminder row (Android item_reminder_row): the preset icon in its circle, the name,
/// "Every 7 days at 09:00" with the description, and the switch. A tap opens the editor.
struct ReminderRowView: View {
  @EnvironmentObject var s: Store
  let row: ReminderRow
  @Binding var enabled: Bool
  let open: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      Button(action: open) {
        HStack(spacing: Space.md) {
          careReminderIcon(row.icon, size: 22).foregroundStyle(tone("primary"))
            .frame(width: 40, height: 40)
            .background(tone("icon_bg"), in: Circle())
          VStack(alignment: .leading, spacing: Space.xxs) {
            Text(row.label ?? s.careReminderName(row.type))
              .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
              .lineLimit(1)
            Text(meta).appFont(.bodySmall).foregroundStyle(ink).lineLimit(2)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Toggle(row.label ?? s.careReminderName(row.type), isOn: $enabled)
        .labelsHidden().tint(tone("primary"))
        .padding(.leading, Space.sm)
    }
    .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
    .accessibilityIdentifier("reminder." + row.type)
  }

  private var meta: String {
    let cadence = s.rq("reminder_row_meta", row.interval, row.interval, row.hour, row.minute)
    guard let description = row.description else { return cadence }
    return cadence + ", " + description
  }
}
