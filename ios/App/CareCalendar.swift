import SwiftUI

/// The care calendar (Android CareCalendarActivity, activity_care_calendar.xml): the month
/// grid with its chevrons, the legend, and the "Today, N tasks" card while something is open
/// today. A day opens the day screen. Reached from the Garden tab's "Care calendar" button.
struct CalendarView: View {
  @EnvironmentObject var s: Store
  /// Any moment in the month on show.
  @State private var month = Date()
  @State private var openDay: Date?

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        CareMonthGrid(month: $month) { day in openDay = day }
        legend.padding(.top, Space.md)
        todayCard
      }
      .padding(.horizontal, Space.gutter)
      .padding(.top, Space.lg).padding(.bottom, Space.xl3)
    }
    .pageTitle(s.r("garden_care_calendar"))
    .navigationDestination(item: $openDay) { day in CareDayView(day: day) }
  }

  /// done / pending / overdue in the lunar legend's soft fills, worst first as on Android.
  private var legend: some View {
    HStack(spacing: 0) {
      legendItem(.bad, s.r("calendar_legend_overdue"))
      legendItem(.neutral, s.r("calendar_legend_pending"))
      legendItem(.good, s.r("calendar_legend_done"))
    }
    .frame(maxWidth: .infinity)
  }

  private func legendItem(_ rating: LunarCalendar.Rating, _ text: String) -> some View {
    HStack(spacing: Space.xs) {
      Circle().fill(lunarDayFill(rating)).frame(width: 12, height: 12)
      Text(text).appFont(.caption).foregroundStyle(ink)
    }
    .padding(.horizontal, 10)
  }

  /// The "Today, 8 May" card with the count of open tasks; hidden when nothing is open.
  @ViewBuilder private var todayCard: some View {
    let now = Date()
    let open = CareDay(s.garden, date: now, today: now, russian: s.russian).entryCount
    if open > 0 {
      todayButton(now: now, subtitle: s.rq("care_tasks_count", open)).padding(.top, Space.lg)
    }
  }

  private func todayButton(now: Date, subtitle: String) -> some View {
    Button {
      openDay = Calendar.current.startOfDay(for: now)
    } label: {
      HStack(spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(s.r("calendar_today_prefix", s.careDayMonth(now)))
            .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
          Text(subtitle).appFont(.bodySmall).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_right", size: 20).foregroundStyle(mutedInk)
      }
      .padding(Space.lg)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
      .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
      .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("careToday")
  }
}

/// The month grid (Android CareCalendarView): chevrons and the month name, the weekday
/// initials, then 42 day cells (six weeks) filled by the day's worst state: overdue, then
/// pending, then done. Days outside the month stay blank. A dot marks today.
struct CareMonthGrid: View {
  @EnvironmentObject var s: Store
  @Binding var month: Date
  let open: (Date) -> Void

  private var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.locale = Locale(identifier: s.locale)
    return c
  }

  var body: some View {
    let cal = calendar
    let first = cal.dateInterval(of: .month, for: month)?.start ?? month
    let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
    let start = cal.date(byAdding: .day, value: -lead, to: first) ?? first
    let days: [Date] = (0..<42).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    return VStack(spacing: 0) {
      header(first)
      weekdays(cal).padding(.top, Space.xs)
      VStack(spacing: 4) {
        ForEach(0..<6, id: \.self) { row in
          HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { column in
              cell(days[row * 7 + column], month: first, calendar: cal)
            }
          }
        }
      }
      .padding(.top, Space.xs)
    }
  }

  private func header(_ first: Date) -> some View {
    HStack(spacing: 0) {
      chevron(-1)
      Text(s.careMonthTitle(first))
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        .frame(maxWidth: .infinity)
        .accessibilityAddTraits(.isHeader)
      chevron(1)
    }
  }

  private func chevron(_ step: Int) -> some View {
    Button {
      if let next = calendar.date(byAdding: .month, value: step, to: month) { month = next }
    } label: {
      Icon("ic_chevron_down", size: 24)
        .rotationEffect(.degrees(step < 0 ? 90 : -90))
        .foregroundStyle(mutedInk)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(step < 0 ? s.r("lunar_prev_month") : s.r("lunar_next_month")))
  }

  /// Android takes the first two letters of each short weekday name, upper case, from the
  /// locale's first day of the week.
  private func weekdays(_ cal: Calendar) -> some View {
    let symbols = cal.shortWeekdaySymbols
    return HStack(spacing: 0) {
      ForEach(0..<7, id: \.self) { i in
        Text(String(symbols[(cal.firstWeekday - 1 + i) % 7].prefix(2)).uppercased())
          .appFont(.caption).foregroundStyle(ink)
          .frame(maxWidth: .infinity)
      }
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private func cell(_ date: Date, month first: Date, calendar cal: Calendar) -> some View {
    if cal.isDate(date, equalTo: first, toGranularity: .month) {
      let state = CareDay(s.garden, date: date, russian: s.russian).state
      let rating = careRating(state)
      let today = cal.isDateInToday(date)
      Button {
        open(cal.startOfDay(for: date))
      } label: {
        ZStack(alignment: .bottom) {
          Ellipse().fill(rating.map(lunarDayFill) ?? Color.clear)
          Text(String(cal.component(.day, from: date)))
            .appFont(.body).monospacedDigit()
            .foregroundStyle(rating.map(lunarDayInk) ?? ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if today {
            Circle().fill(tone("primary")).frame(width: 4, height: 4).padding(.bottom, 3)
          }
        }
        .frame(maxWidth: .infinity).frame(height: 44)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(s.careDayMonth(date)))
      .accessibilityValue(Text(careStateName(state)))
    } else {
      Color.clear.frame(maxWidth: .infinity).frame(height: 44).accessibilityHidden(true)
    }
  }

  /// The fill a care state borrows from the lunar palette; nil for a day without tasks.
  private func careRating(_ state: CareDay.State) -> LunarCalendar.Rating? {
    switch state {
    case .overdue: return .bad
    case .pending: return .neutral
    case .done: return .good
    case .empty: return nil
    }
  }

  private func careStateName(_ state: CareDay.State) -> String {
    switch state {
    case .overdue: return s.r("calendar_legend_overdue")
    case .pending: return s.r("calendar_legend_pending")
    case .done: return s.r("calendar_legend_done")
    case .empty: return s.r("calendar_empty_day")
    }
  }
}
