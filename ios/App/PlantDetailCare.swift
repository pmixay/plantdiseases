import SwiftUI

// The plant screen's Care tab (PlantDetailActivity.render): the cure plan, the "last
// watered" line, the adaptive watering offer and the entries to the light meter and the
// water calculator. The plant doctor is a button of the screen's bar (PlantDetail.swift).

struct PlantCareTab: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  @Binding var message: String?
  var openSchedule: () -> Void
  /// Opens the plant's own camera (PlantScanView), as the page's Scan tile does.
  var openCamera: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      PlantCurePlanCard(plant: plant, message: $message, openSchedule: openSchedule,
        openCamera: openCamera)
      if let last = plant.lastDone(ReminderPresets.watering) {
        Text(s.r("reminder_streak_last_watered", s.relativeDay(last)))
          .appFont(.caption).foregroundStyle(ink).padding(.horizontal, Space.xs)
      }
      PlantAdaptiveWateringCard(plant: plant, message: $message)
      NavigationLink {
        LightMeterView()
      } label: {
        PlantEntryCard(
          icon: "ic_light", title: s.r("light_meter_entry_title"),
          subtitle: s.r("light_meter_entry_subtitle"))
      }
      .buttonStyle(.plain)
      NavigationLink {
        WaterCalculatorView()
      } label: {
        PlantEntryCard(
          icon: "ic_watering", title: s.r("water_calc_entry_title"),
          subtitle: s.r("water_calc_entry_subtitle"))
      }
      .buttonStyle(.plain)
    }
  }
}

/// CarePlanCardView as the cure plan (isCurePlan): built from the newest reading's
/// diagnosis and the plant's species. Its states: waiting for a first scan, loading, failed
/// with Retry, or the plan with its four pills, the disease note, the re-check line and
/// "Use as reminder defaults". A loaded plan also starts the treatment course once.
struct PlantCurePlanCard: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  @Binding var message: String?
  var openSchedule: () -> Void
  /// "Scan now" while the plant has no scan: its own camera.
  var openCamera: () -> Void
  @State private var plan: ScanCarePlan?
  @State private var offline = false
  @State private var failed = false
  @State private var loading = false
  @State private var attempt = 0

  var body: some View {
    let scan = s.garden.latestReading(of: plant.id)
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("cure_plan_title")).appFont(size: TextSize.titleSmall, weight: .bold)
        .foregroundStyle(ink).accessibilityAddTraits(.isHeader)
      Text(subtitle).appFont(.bodySmall).foregroundStyle(ink).padding(.top, Space.xxs)
      Group {
        if scan == nil {
          problem(
            s.r("care_plan_awaiting_scan"), action: s.r("care_plan_scan_now"), run: openCamera)
        } else if let plan {
          content(plan)
        } else if failed {
          problem(s.r("care_plan_unavailable"), action: s.r("care_plan_retry")) { attempt += 1 }
        } else {
          HStack(spacing: Space.sm) {
            ProgressView().tint(leaf)
            Text(s.r("care_plan_loading")).appFont(.body).foregroundStyle(ink)
          }
        }
      }
      .padding(.top, Space.md)
    }
    .plantDetailCard()
    .task(id: "\(scan?.id.uuidString ?? "-")#\(attempt)") {
      if let scan { await load(scan) }
    }
  }

  private var speciesDisplay: String? {
    if !plant.species.isEmpty { return plant.species }
    if let name = plant.scientificName, !name.isEmpty { return name }
    return nil
  }

  private var subtitle: String {
    if offline { return s.r("care_plan_subtitle_offline") }
    guard let name = speciesDisplay, name.lowercased() != "unknown" else {
      return s.r("care_plan_subtitle_unknown")
    }
    return s.r("care_plan_subtitle_species", name)
  }

  private func problem(_ text: String, action: String, run: @escaping () -> Void) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text(text).appFont(.body).foregroundStyle(ink)
      Button(action: run) { ButtonLabel(action) }.appButton(.tonal)
    }
  }

  @ViewBuilder private func content(_ plan: ScanCarePlan) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      let pills = self.pills(plan)
      LazyVGrid(
        columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)],
        alignment: .leading, spacing: Space.sm
      ) {
        ForEach(pills, id: \.label) { pill in
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: 6) {
              Icon(pill.icon, size: 16).foregroundStyle(leaf)
              Text(pill.label.uppercased(with: Locale(identifier: s.locale)))
                .appFont(.caption).foregroundStyle(ink).lineLimit(1)
            }
            Text(pill.value).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(2)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Space.md).padding(.vertical, 10)
          .background(tone("surface_variant"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
          .accessibilityElement(children: .combine)
        }
      }
      if let note = plan.key_action?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(s.r("care_plan_disease_note")).appFont(.caption).foregroundStyle(ink)
          Text(note).appFont(.body).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .statusPanel(.warning)
      }
      Text(s.r("care_plan_follow_up", plan.follow_up_days ?? 14)).appFont(.caption)
        .foregroundStyle(ink)
      Button(action: { apply(plan) }) {
        ButtonLabel(s.r("care_plan_use_for_reminders"), icon: "ic_clock")
      }
      .appButton(.outlined, fullWidth: true)
      .accessibilityIdentifier("curePlanApply")
    }
  }

  private struct Pill {
    let icon: String
    let label: String
    let value: String
  }

  private func pills(_ plan: ScanCarePlan) -> [Pill] {
    var rows = [Pill]()
    let water: String
    if let days = plan.wateringDays {
      water = s.r("care_plan_watering_days", days)
    } else {
      water = s.r("care_plan_watering_as_needed")
    }
    rows.append(Pill(icon: "ic_watering", label: s.r("care_plan_watering"), value: water))
    if let weeks = plan.fertilise_weeks, weeks > 0 {
      rows.append(
        Pill(
          icon: "ic_treatment", label: s.r("care_plan_fertilising"),
          value: s.r("care_plan_fertilising_weeks", weeks)))
    }
    rows.append(
      Pill(
        icon: "ic_light", label: s.r("care_plan_light"),
        value: lightText(PlantLightTier(plan.light_tier))))
    if let humidity = plan.humidity_target, !humidity.isEmpty {
      rows.append(Pill(icon: "ic_warning", label: s.r("care_plan_humidity"), value: humidity))
    }
    return rows
  }

  private func lightText(_ tier: PlantLightTier) -> String {
    switch tier {
    case .low: return s.r("care_plan_light_low")
    case .medium: return s.r("care_plan_light_medium")
    case .direct: return s.r("care_plan_light_direct")
    case .bright: return s.r("care_plan_light_bright")
    }
  }

  /// "Use as reminder defaults": the plan's watering and feeding become the plant's schedule,
  /// then the schedule sheet opens for the owner to check (ReminderScheduleSheet).
  private func apply(_ plan: ScanCarePlan) {
    let defaults = PlantDetailRules.scheduleDefaults(
      wateringDays: plan.wateringDays, fertiliseWeeks: plan.fertilise_weeks)
    let id = plant.id
    if s.update({ garden in
      guard let i = garden.plants.firstIndex(where: { $0.id == id }) else { return }
      if let water = defaults.water { garden.plants[i].interval = water }
      if let feed = defaults.feed {
        garden.plants[i].fertilizeInterval = feed
        garden.plants[i].lastFed = garden.plants[i].lastFed ?? Date()
      }
    }) {
      s.scheduleCare(id)
      message = s.r("care_plan_reminders_applied")
      openSchedule()
    }
  }

  private func load(_ scan: Scan) async {
    guard !loading else { return }
    let stored = PlantDetailRules.storedTreatment(scan.result, russian: s.russian)
    failed = false
    if s.demo {
      useFallback(scan, stored: stored)
      return
    }
    loading = true
    defer { loading = false }
    do {
      let request = try ScanRequests.carePlan(
        disease: scan.result.class_name ?? "", species: plant.scientificName ?? speciesDisplay,
        locale: s.locale, season: Hemisphere.carePlanSeason())
      let served: ScanCarePlan = try await API.fetch(request)
      offline = false
      plan = served
      start(scan, served: served, stored: stored)
    } catch {
      s.report(error)
      useFallback(scan, stored: stored)
    }
  }

  /// storedTreatmentPlan: without the server, the scan's own treatment is a basic plan.
  private func useFallback(_ scan: Scan, stored: [String]) {
    guard !stored.isEmpty,
      let data = try? JSONSerialization.data(withJSONObject: [
        "key_action": stored[0], "follow_up_days": 14, "treatment": stored,
      ]),
      let fallback = try? JSONDecoder().decode(ScanCarePlan.self, from: data)
    else {
      failed = true
      return
    }
    offline = true
    plan = fallback
    start(scan, served: nil, stored: stored)
  }

  private func start(_ scan: Scan, served: ScanCarePlan?, stored: [String]) {
    guard s.garden.shouldStartTreatment(for: plant.id, from: scan),
      let course = PlantDetailRules.treatment(served: served, stored: stored, source: scan.id)
    else { return }
    let id = plant.id
    var started = false
    if s.update({ started = $0.startTreatment(course, for: id, from: scan) }), started {
      s.scheduleCare(id)
    }
  }
}

/// detail_adaptive_watering_card: when the owner waters on a different rhythm than the
/// reminder, offer the measured interval. "Not now" hides this offer on this phone.
struct PlantAdaptiveWateringCard: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  @Binding var message: String?
  @State private var dismissed = false

  var body: some View {
    if let hint = WateringAdvice.suggestion(log: plant.careLog, interval: plant.interval),
      !dismissed && !Self.wasDismissed(plant.id, hint.proposed)
    {
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("adaptive_watering_title", hint.current, hint.proposed))
          .appFont(size: TextSize.body, weight: .medium).foregroundStyle(ink)
        Text(
          s.r("adaptive_watering_subtitle", hint.samples, String(format: "%.1f", hint.meanGapDays))
        )
        .appFont(.caption).foregroundStyle(ink).padding(.top, Space.xxs)
        HStack(spacing: Space.sm) {
          Button {
            apply(hint.proposed)
          } label: {
            ButtonLabel(s.r("adaptive_watering_apply", hint.proposed))
          }
          .appButton(.filled)
          .accessibilityIdentifier("adaptiveApply")
          Button {
            Self.dismiss(plant.id, hint.proposed)
            dismissed = true
          } label: {
            ButtonLabel(s.r("adaptive_watering_dismiss"))
          }
          .appButton(.text)
        }
        .padding(.top, Space.md)
      }
      .padding(.horizontal, 14).padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(leaf, lineWidth: 1))
    }
  }

  private func apply(_ days: Int) {
    let id = plant.id
    if s.update({ garden in
      if let i = garden.plants.firstIndex(where: { $0.id == id }) { garden.plants[i].interval = days }
    }) {
      s.scheduleCare(id)
      message = s.r("adaptive_watering_applied", days)
    }
  }

  private static func key(_ id: UUID, _ proposed: Int) -> String {
    "adaptiveWateringDismissed.\(id.uuidString).\(proposed)"
  }

  static func wasDismissed(_ id: UUID, _ proposed: Int) -> Bool {
    UserDefaults.standard.bool(forKey: key(id, proposed))
  }

  static func dismiss(_ id: UUID, _ proposed: Int) {
    UserDefaults.standard.set(true, forKey: key(id, proposed))
  }
}
