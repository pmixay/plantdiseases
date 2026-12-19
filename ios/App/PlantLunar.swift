import SwiftUI

/// The lunar calendar of one plant, on its detail screen only (Android LunarCalendarView,
/// view_lunar_calendar.xml, under the plant screen's "LUNAR CALENDAR" label). Two cards: the
/// month grid with the day panel under it and the legend, then the upcoming favourable
/// days. Today's phase is always shown. The grid, the day's tasks and the upcoming days
/// need Plus: without it they are blurred under a glass overlay whose "See plans" opens the
/// plans.
struct PlantLunar: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let plant: Plant
  /// The "LUNAR CALENDAR" label above the cards; a screen that draws its own passes false.
  var showsTitle: Bool = true
  @State private var month = LunarCalendar.clamp(YearMonth(lunarToday()))
  @State private var picked = LunarCalendar.clamp(lunarToday())
  @State private var showPlans = false

  /// Nothing is locked while plans are hidden (Android `ProUi.allows`).
  private var unlocked: Bool { !PlanCatalog.offered || session.tier >= .plus }
  private var category: PlantCategory { plant.category }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if showsTitle {
        Text(s.r("lunar_title"))
          .appFont(size: TextSize.caption, weight: .medium)
          .tracking(0.06 * TextSize.caption).textCase(.uppercase)
          .foregroundStyle(ink)
          .padding(.top, Space.lg).padding(.bottom, 14)
          .accessibilityAddTraits(.isHeader)
      }
      monthCard
      upcomingCard.padding(.top, Space.md)
    }
    .navigationDestination(isPresented: $showPlans) { PlansView() }
  }

  // MARK: Month card

  private var monthCard: some View {
    VStack(alignment: .leading, spacing: 0) {
      LunarLockedGate(locked: !unlocked, minHeight: 230, open: { showPlans = true }) {
        LunarMonthGrid(month: $month, picked: $picked, category: category)
      }
      Hairline().padding(.top, Space.lg)
      dayPanel.padding(.top, Space.lg)
      legend.padding(.top, Space.lg)
    }
    .lunarCard()
  }

  /// The selected day (today until a member picks another): its title, the category note,
  /// the moon, the phase and the sign, then the day's tasks behind the gate.
  private var dayPanel: some View {
    let info = LunarCalendar.dayInfo(picked, category: category)
    let today = lunarToday()
    let inRange = LunarCalendar.isInRange(today)
    let date = s.careDayMonth(picked.start(in: .current))
    return VStack(alignment: .leading, spacing: 0) {
      Text(picked == today && inRange ? s.r("lunar_today", date) : date)
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(tone("primary"))
      Text(s.r("lunar_category_note", s.lunarCategoryName(category)))
        .appFont(.caption).foregroundStyle(ink).padding(.top, 2)
      if !inRange {
        Text(s.r("lunar_out_of_range")).appFont(.caption).foregroundStyle(tone("warning_amber"))
          .padding(.top, 2)
      }
      HStack(spacing: Space.lg) {
        MoonPhaseView(cycle: LunarCalendar.cyclePosition(picked))
        VStack(alignment: .leading, spacing: 2) {
          Text(s.lunarPhaseName(info.phase)).appFont(size: TextSize.titleSmall).foregroundStyle(ink)
          HStack(spacing: Space.xs) {
            lunarZodiacIcon(info.zodiac, size: 20).foregroundStyle(tone("primary"))
            Text(s.lunarZodiacName(info.zodiac)).appFont(.body).foregroundStyle(ink)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.top, Space.md)
      .accessibilityElement(children: .combine)
      LunarLockedGate(locked: !unlocked, minHeight: 200, open: { showPlans = true }) {
        recommendations(info)
      }
      .padding(.top, Space.lg)
    }
  }

  private func recommendations(_ info: LunarCalendar.DayInfo) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("lunar_good_for")).appFont(.bodySmall).foregroundStyle(tone("primary"))
      tasks(info.favourable).padding(.top, Space.sm)
      Text(s.r("lunar_avoid")).appFont(.bodySmall).foregroundStyle(tone("disease_red"))
        .padding(.top, Space.lg)
      tasks(info.avoid).padding(.top, Space.sm)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Equal tiles: the task's icon in `primary` over its name in 12 bold.
  @ViewBuilder private func tasks(_ list: [LunarCalendar.Task]) -> some View {
    if !list.isEmpty {
      HStack(alignment: .top, spacing: 0) {
        ForEach(list, id: \.self) { task in
          VStack(spacing: Space.xs) {
            lunarTaskIcon(task, size: 24).foregroundStyle(tone("primary"))
            Text(s.lunarTaskName(task)).appFont(.caption).foregroundStyle(ink)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .accessibilityElement(children: .combine)
        }
      }
    }
  }

  private var legend: some View {
    VStack(alignment: .leading, spacing: 0) {
      legendRow(.good)
      legendRow(.neutral)
      legendRow(.bad)
    }
  }

  private func legendRow(_ rating: LunarCalendar.Rating) -> some View {
    HStack(spacing: Space.sm) {
      Circle().fill(lunarDayFill(rating)).frame(width: 12, height: 12)
      Text(s.lunarRatingLegend(rating)).appFont(.bodySmall).foregroundStyle(ink)
    }
    .padding(.vertical, Space.xs)
  }

  // MARK: Upcoming card

  private var upcomingCard: some View {
    LunarLockedGate(locked: !unlocked, minHeight: 200, open: { showPlans = true }) {
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("lunar_upcoming"))
          .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
          .accessibilityAddTraits(.isHeader)
        VStack(spacing: 0) {
          ForEach(
            LunarCalendar.upcomingFavourable(
              from: LunarCalendar.clamp(lunarToday()), limit: 4, category: category),
            id: \.date
          ) { info in
            upcomingRow(info)
          }
        }
        .padding(.top, Space.xs)
      }
      .lunarCard()
    }
  }

  /// item_lunar_favourable_day: the green dot, the date, the sign, a chevron. A tap picks
  /// that day in the grid.
  private func upcomingRow(_ info: LunarCalendar.DayInfo) -> some View {
    Button {
      picked = info.date
      month = YearMonth(info.date)
    } label: {
      HStack(spacing: Space.md) {
        Circle().fill(lunarDayFill(.good)).frame(width: 12, height: 12)
        VStack(alignment: .leading, spacing: 2) {
          Text(s.careDayMonth(info.date.start(in: .current)))
            .appFont(.body).foregroundStyle(tone("primary"))
          HStack(spacing: Space.sm) {
            lunarZodiacIcon(info.zodiac, size: 20).foregroundStyle(tone("primary"))
            Text(s.lunarZodiacName(info.zodiac)).appFont(.body).foregroundStyle(ink)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_right", size: 20).foregroundStyle(mutedInk)
      }
      .padding(.vertical, Space.md)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// Today as a calendar date in the phone's time zone.
func lunarToday() -> CivilDate { CivilDate(Date(), calendar: .current) }

/// The month grid of the lunar card: the chevrons and the month, Monday-first weekday
/// names, and 36pt day cells filled by the day's rating, a ring on the picked day and a dot
/// under today. The chevrons stop at the ends of the calendar's window.
struct LunarMonthGrid: View {
  @EnvironmentObject var s: Store
  @Binding var month: YearMonth
  @Binding var picked: CivilDate
  let category: PlantCategory

  var body: some View {
    let first = month.firstDay
    let lead = first.weekday - 1
    let count = lead + month.lengthOfMonth
    let total = count + (7 - count % 7) % 7
    let rows = total / 7
    return VStack(spacing: 0) {
      header
      weekdays.padding(.top, Space.md)
      VStack(spacing: 4) {
        ForEach(0..<rows, id: \.self) { row in
          HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { column in
              cell(first.plusDays(row * 7 + column - lead))
            }
          }
        }
      }
      .padding(.top, Space.sm)
    }
  }

  private var header: some View {
    HStack(spacing: 0) {
      step(-1)
      Text(s.careMonthTitle(month.firstDay.start(in: .current)))
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        .frame(maxWidth: .infinity)
        .accessibilityAddTraits(.isHeader)
      step(1)
    }
  }

  private func step(_ n: Int) -> some View {
    let target = month.plusMonths(n)
    let enabled = LunarCalendar.clamp(target) == target
    return Button {
      month = target
    } label: {
      Icon("ic_chevron_right", size: 24)
        .rotationEffect(.degrees(n < 0 ? 180 : 0))
        .foregroundStyle(mutedInk)
        .opacity(enabled ? 1 : 0.28)
        .frame(width: 32, height: 32)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .accessibilityLabel(Text(n < 0 ? s.r("lunar_prev_month") : s.r("lunar_next_month")))
  }

  private var weekdays: some View {
    let names = [
      s.r("lunar_dow_mon"), s.r("lunar_dow_tue"), s.r("lunar_dow_wed"), s.r("lunar_dow_thu"),
      s.r("lunar_dow_fri"), s.r("lunar_dow_sat"), s.r("lunar_dow_sun"),
    ]
    return HStack(spacing: 0) {
      ForEach(0..<7, id: \.self) { i in
        Text(names[i]).appFont(.bodySmall).foregroundStyle(ink).frame(maxWidth: .infinity)
      }
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder private func cell(_ date: CivilDate) -> some View {
    let inMonth = date.year == month.year && date.month == month.month
    // The window holds whole months, so every day of a month on show is inside it; a day
    // of another month stays blank (no faded text).
    if !inMonth || !LunarCalendar.isInRange(date) {
      Color.clear.frame(height: 36).frame(maxWidth: .infinity).accessibilityHidden(true)
    } else {
      let rating = LunarCalendar.rating(date, category: category)
      let selected = date == picked
      let today = date == lunarToday()
      Button {
        picked = date
      } label: {
        ZStack(alignment: .bottom) {
          Circle().fill(lunarDayFill(rating))
          if selected { Circle().strokeBorder(tone("primary"), lineWidth: Stroke.focus) }
          Text(String(date.day)).appFont(.body).monospacedDigit()
            .foregroundStyle(lunarDayInk(rating))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if today {
            Circle().fill(tone("primary")).frame(width: 4, height: 4).padding(.bottom, 3)
          }
        }
        .frame(width: 36, height: 36)
        .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .frame(maxWidth: .infinity)
      .accessibilityLabel(
        Text(s.careDayMonth(date.start(in: .current)) + ", " + s.lunarRatingLegend(rating)))
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }
}

/// Android's ProLockedOverlayView over a part of the lunar card: the part is blurred and
/// hidden from VoiceOver, and a Liquid Glass layer over it carries the "Plus" badge, the
/// title, the text and "See plans". A tap anywhere on it opens the plans. `minHeight` keeps
/// the part tall enough for the overlay while it is locked.
struct LunarLockedGate<Content: View>: View {
  @EnvironmentObject var s: Store
  let locked: Bool
  var minHeight: CGFloat = 0
  let open: () -> Void
  @ViewBuilder var content: Content

  var body: some View {
    if locked {
      ZStack {
        content
          .frame(minHeight: minHeight, alignment: .top)
          .blur(radius: 4)
          .opacity(0.78)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
          .overlay { Color.clear.glass(corner: Radius.lg) }
        gate
      }
      .contentShape(Rectangle())
      .onTapGesture(perform: open)
    } else {
      content
    }
  }

  private var gate: some View {
    VStack(spacing: 0) {
      Text(s.r("pro_locked_badge"))
        .appFont(size: TextSize.caption, weight: .black)
        .tracking(0.08 * TextSize.caption)
        .foregroundStyle(tone("primary_dark"))
        .padding(.horizontal, Space.md).padding(.vertical, Space.xs)
        .background(tone("primary_light"), in: Capsule())
      Text(s.r("pro_lunar_locked_title"))
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .padding(.top, Space.sm)
      Text(s.r("pro_lunar_locked_body"))
        .appFont(.bodySmall).foregroundStyle(ink)
        .multilineTextAlignment(.center).lineLimit(3)
        .padding(.top, Space.xs)
      Button(action: open) { Text(s.r("pro_unlock")) }
        .appButton(.filled)
        .padding(.top, Space.md)
        .accessibilityIdentifier("lunarSeePlans")
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity)
  }
}

extension View {
  /// The lunar cards: `App.GlassCard` with Android's `surface` fill (view_lunar_calendar).
  func lunarCard() -> some View {
    padding(Space.lg).frame(maxWidth: .infinity, alignment: .leading)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
      )
  }
}
