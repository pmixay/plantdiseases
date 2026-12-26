import SwiftUI

/// One day of care (Android CareDayActivity, activity_care_day.xml): on today the work missed
/// on earlier days under a red "Overdue" header, then the open tasks of the day, then a
/// "Show completed (N)" toggle over the finished ones. Ticking a task marks it done with an
/// "Undo" message; a row opens the task screen.
struct CareDayView: View {
  @EnvironmentObject var s: Store
  /// Local midnight of the day.
  let day: Date
  @State private var showDone = false
  @State private var undo: CareUndo?
  @State private var opened: CareTaskRoute?

  var body: some View {
    let now = Date()
    let care = CareDay(s.garden, date: day, today: now, russian: s.russian)
    let isToday = Calendar.current.isDate(day, inSameDayAs: now)
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if !care.overdueEntries.isEmpty {
          Text(s.r("calendar_overdue_header"))
            .appFont(.caption).tracking(0.06 * TextSize.caption).textCase(.uppercase)
            .foregroundStyle(tone("disease_red"))
            .padding(.bottom, Space.sm)
            .accessibilityAddTraits(.isHeader)
          rows(care.overdueEntries)
        }
        rows(care.pendingEntries)
        if !care.doneEntries.isEmpty {
          doneToggle(care.doneEntries.count)
          if showDone { rows(care.doneEntries) }
        }
        if care.overdueEntries.isEmpty && care.pendingEntries.isEmpty && care.doneEntries.isEmpty {
          Text(s.r("calendar_empty_day"))
            .appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, Space.xl2)
        }
      }
      .padding(.horizontal, Space.gutter)
      .padding(.top, Space.lg).padding(.bottom, Space.xl3)
    }
    .navigationTitle(title(isToday))
    .pushedPage()
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 0) {
          Text(title(isToday)).appFont(.toolbar).foregroundStyle(ink).lineLimit(1)
          Text(s.rq("care_tasks_count", care.entryCount)).appFont(.bodySmall)
            .foregroundStyle(ink).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
      }
    }
    .pageBackground()
    .navigationDestination(item: $opened) { route in CareTaskView(entry: route.entry) }
    .overlay(alignment: .bottom) {
      if undo != nil {
        CareUndoBar(text: s.r("task_mark_done"), action: s.r("task_undo")) {
          if let point = undo { s.update { $0.restore(point) } }
          if let point = undo { s.scheduleCare(point.plantID) }
          undo = nil
        } dismiss: {
          undo = nil
        }
      }
    }
    .animation(.easeOut(duration: 0.2), value: undo)
  }

  /// "Today, 8 May" on today, otherwise "8 May" with an upper-case first letter.
  private func title(_ isToday: Bool) -> String {
    let date = s.careDayMonth(day)
    if isToday { return s.r("calendar_today_prefix", date) }
    return date.prefix(1).uppercased() + date.dropFirst()
  }

  private func rows(_ entries: [CareDay.Entry]) -> some View {
    VStack(spacing: Space.sm) {
      ForEach(entries) { entry in
        CareTaskRow(
          entry: entry, open: { opened = CareTaskRoute(entry: entry) },
          complete: { complete(entry) })
      }
    }
    .padding(.bottom, Space.sm)
  }

  private func doneToggle(_ count: Int) -> some View {
    Button {
      showDone.toggle()
    } label: {
      Text(showDone ? s.r("calendar_hide_done") : s.r("calendar_show_done", count))
        .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(tone("primary"))
        .padding(Space.xs)
    }
    .buttonStyle(.plain)
    .padding(.top, Space.sm)
    .accessibilityIdentifier("careShowDone")
  }

  private func complete(_ entry: CareDay.Entry) {
    var point: CareUndo?
    if s.update({ garden in point = garden.complete(entry) }), let point {
      s.scheduleCare(point.plantID)
      undo = point
    }
  }
}

/// One task row (Android item_care_task): the time, the task's icon, its name, the plant and
/// its room, and a checkbox. A done row stays ticked and cannot be unticked.
struct CareTaskRow: View {
  @EnvironmentObject var s: Store
  let entry: CareDay.Entry
  /// Opens the task screen; nil pushes it with a navigation link instead.
  var open: (() -> Void)? = nil
  let complete: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      if let open {
        Button(action: open) { leading }.buttonStyle(.plain)
      } else {
        NavigationLink {
          CareTaskView(entry: entry)
        } label: {
          leading
        }
        .buttonStyle(.plain)
      }
      CareCheckbox(checked: entry.done, action: complete)
        .padding(.leading, Space.sm)
    }
    .padding(Space.md)
    .frame(minHeight: 48)
    .background(tone("icon_bg"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
  }

  private var leading: some View {
    HStack(spacing: 0) {
      Text(s.careTime(entry.due))
        .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink)
        .frame(width: 48, alignment: .leading)
      careReminderIcon(entry.type, size: 28)
        .foregroundStyle(tone("primary"))
        .padding(.leading, Space.sm)
      VStack(alignment: .leading, spacing: 0) {
        Text(entry.label ?? s.careReminderName(entry.type))
          .appFont(.body).foregroundStyle(ink).lineLimit(1)
        Text(place).appFont(.caption).foregroundStyle(ink).lineLimit(1)
      }
      .padding(.leading, Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .contentShape(Rectangle())
  }

  /// "Venus flytrap, Office": the plant and its room when it has one.
  private var place: String {
    let room = entry.plant.room.trimmingCharacters(in: .whitespacesAndNewlines)
    return room.isEmpty ? entry.plant.name : entry.plant.name + ", " + room
  }
}

/// Material's checkbox on a 48pt target: an outlined square, or `primary` with a check.
struct CareCheckbox: View {
  @EnvironmentObject var s: Store
  let checked: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
          .fill(checked ? tone("primary") : Color.clear)
        RoundedRectangle(cornerRadius: 2, style: .continuous)
          .strokeBorder(checked ? tone("primary") : mutedInk, lineWidth: 2)
        if checked { Icon("ic_check", size: 14).foregroundStyle(tone("on_primary")) }
      }
      .frame(width: 18, height: 18)
      .frame(width: 48, height: 48)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(checked)
    .accessibilityLabel(Text(s.r("task_mark_done")))
    .accessibilityAddTraits(checked ? .isSelected : [])
  }
}

/// Android's Snackbar with an action ("Done" and "Undo"), on glass at the bottom; it goes
/// after four seconds or on a tap. The design system's `.snackbar` has no action button.
struct CareUndoBar: View {
  let text: String
  let action: String
  let run: () -> Void
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: Space.md) {
      Text(text).appFont(.bodyMedium).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: run) {
        Text(action).appFont(.bodyMedium).foregroundStyle(tone("primary"))
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("careUndo")
    }
    .padding(.horizontal, Space.lg).padding(.vertical, 14)
    .glass(corner: Radius.md, interactive: true)
    .padding(.horizontal, Space.lg).padding(.bottom, Space.sm)
    .transition(.move(edge: .bottom).combined(with: .opacity))
    .task {
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      dismiss()
    }
  }
}

/// The open and finished work of one day as task rows, for screens that embed a day (Home's
/// "Do today"). `today` is kept for those callers: as on Android, any open row can be ticked.
struct CareTasks: View {
  @EnvironmentObject var s: Store
  let day: CareDay
  let today: Bool

  var body: some View {
    VStack(spacing: Space.sm) {
      ForEach(day.overdueEntries + day.pendingEntries + day.doneEntries) { entry in
        CareTaskRow(entry: entry, complete: { complete(entry) })
      }
    }
  }

  private func complete(_ entry: CareDay.Entry) {
    var point: CareUndo?
    if s.update({ garden in point = garden.complete(entry) }), let point {
      s.scheduleCare(point.plantID)
      s.message = s.r("task_mark_done")
    }
  }
}

/// A task row as a navigation value: two rows are the same route when they are the same
/// task occurrence.
struct CareTaskRoute: Hashable, Identifiable {
  let entry: CareDay.Entry
  var id: String { entry.id }
  static func == (a: CareTaskRoute, b: CareTaskRoute) -> Bool { a.id == b.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
