import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class CareAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    let store = Store.shared
    guard !store.demo else { return true }
    UNUserNotificationCenter.current().delegate = self
    store.registerCareActions()
    store.refreshCare()
    return true
  }

  // UIKit asserts that a response is completed on the main thread. The async forms of these
  // methods complete on a background one when nonisolated, so both use the handler.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let action = CareNotice.Action(rawValue: response.actionIdentifier)
    let id = response.notification.request.identifier
    Task { @MainActor in
      if let action { await Store.shared.handleCareAction(action, id: id) }
      completionHandler()
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }
}

extension Store {
  func registerCareActions() {
    guard !demo else { return }
    // garden.json has complete file protection. Unlocking makes it available
    // without requiring a foreground scene.
    let done = UNNotificationAction(
      identifier: CareNotice.Action.done.rawValue, title: r("reminder_action_done"),
      options: [.authenticationRequired])
    let snooze = UNNotificationAction(
      identifier: CareNotice.Action.snooze.rawValue, title: r("reminder_action_snooze"),
      options: [.authenticationRequired])
    let category = UNNotificationCategory(
      identifier: CareRequest.category, actions: [done, snooze], intentIdentifiers: [])
    UNUserNotificationCenter.current().setNotificationCategories([category])
  }

  fileprivate func handleCareAction(_ action: CareNotice.Action, id: String) async {
    guard !demo, readable else { return }
    var next = garden
    guard next.respond(to: id, action: action, now: Date()), update({ $0 = next }) else { return }
    await refreshCare()?.value
  }

  /// Only the existing in-app care edits may ask for permission.
  func scheduleCare(_ id: UUID) {
    guard !demo, readable else { return }
    guard garden.plant(id)?.reminderRows.contains(where: { $0.enabled }) == true else {
      refreshCare()
      return
    }
    Task {
      let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .sound])
      if allowed == false {
        update { g in
          guard let i = g.plants.firstIndex(where: { $0.id == id }) else { return }
          g.plants[i].wateringReminder = false
          g.plants[i].feedingReminder = false
          g.plants[i].snoozes = nil
          for j in (g.plants[i].reminders ?? []).indices { g.plants[i].reminders?[j].notify = false }
        }
      }
      if allowed != true { message = r("reminder_notifications_permission") }
      refreshCare()
    }
  }

  @discardableResult
  func refreshCare() -> Task<Void, Never>? {
    guard !demo, readable else { return nil }
    return careRefresh.request { [self] in
      let plan = CareNoticePlanner.plan(garden, now: Date()).map { careRequest($0) }
      let success = await CareRequest.reconcile(plan)
      if !success {
        message = t(
          "Some reminders could not be scheduled.",
          "Не удалось запланировать часть напоминаний.")
      }
    }
  }

  /// Android's PlantReminderWorker uses the description or the reminder's name for the body.
  private func careRequest(_ notice: CareNotice) -> CareRequest {
    let plant = notice.title
    let row = notice.row
    let name = row.label ?? careReminderName(row.type)
    let title: String
    if let label = row.label {
      title = r("reminder_notif_generic", label, plant)
    } else {
      switch row.type {
      case "watering": title = r("reminder_notif_watering", plant)
      case "check": title = r("reminder_notif_check", plant)
      case "fertilize": title = r("reminder_notif_fertilize", plant)
      default: title = r("reminder_notif_generic", name, plant)
      }
    }
    return CareRequest(id: notice.id, date: notice.date, title: title, body: row.description ?? name)
  }
}

/// Keep notification framework objects local to this operation.
private struct CareRequest: Sendable {
  static let category = "plant.care"
  let id: String
  let date: Date
  let title: String
  let body: String

  static func reconcile(_ plan: [CareRequest]) async -> Bool {
    let center = UNUserNotificationCenter.current()
    let status = await center.notificationSettings().authorizationStatus
    let allowed = status == .authorized || status == .provisional || status == .ephemeral
    let desired = allowed ? plan : []
    let pending = await center.pendingNotificationRequests()
    let obsolete = CareNoticePlanner.obsolete(
      pending: pending.map(\.identifier), keeping: Set(desired.map(\.id)))
    if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }

    // Pin each local wall time to the instant the planner chose. This also
    // disambiguates repeated hours and preserves a 24-hour snooze across DST.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    var success = true
    for item in desired where item.date > Date() {
      if let old = pending.first(where: { $0.identifier == item.id }),
        old.content.title == item.title, old.content.body == item.body,
        old.content.categoryIdentifier == category
      { continue }

      let content = UNMutableNotificationContent()
      content.title = item.title
      content.body = item.body
      content.sound = .default
      content.categoryIdentifier = category
      let parts = calendar.dateComponents(
        [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: item.date)
      let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
      do {
        try await center.add(UNNotificationRequest(identifier: item.id, content: content, trigger: trigger))
      } catch {
        // Keep the other jobs and all switches intact. The next refresh retries missing requests.
        success = false
      }
    }
    return success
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

  private func write(_ change: (inout Plant) -> Void) -> Bool {
    // Apply just the edit to the current plant. A background action may have
    // updated its anchors and log while the sheet was open.
    guard let i = s.garden.plants.firstIndex(where: { $0.id == plantID }),
      s.update({ change(&$0.plants[i]) })
    else { return false }
    s.scheduleCare(plantID)
    return true
  }
}

/// The reminder rows, the empty note and the "Add reminder" button, with the editor sheet.
/// `saved` gets Android's confirmation ("Reminder saved", "Reminder deleted").
struct ReminderList: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  let write: ((inout Plant) -> Void) -> Bool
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
                _ = write { $0.setReminder(row.source, enabled: on) }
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
          guard write({ $0.save(draft, editing: target.row?.source) }) else { return false }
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
      guard write({ $0.deleteReminder(row.source) }) else { return false }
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
