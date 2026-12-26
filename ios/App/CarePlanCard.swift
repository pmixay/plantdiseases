import SwiftUI

/// Android's `CarePlanCardView`: one card for the result's cure plan, the species page's
/// care plan and the plant page. A header that folds the card (closed at first), then the
/// loading, failed or filled state: four pills, the disease note, the follow-up, the
/// optional reminder button and, behind "Show details", the fuller plan.
struct CarePlanCard: View {
  enum Phase {
    case loading
    /// A failed load: Android's text unless a limit names itself.
    case failed(String?)
    /// A plant that has no scan yet: the retry button becomes "Scan now".
    case awaitingScan
    case plan(ScanCarePlan, offline: Bool)
  }

  @EnvironmentObject var s: Store
  /// A plan for a diagnosis is a cure plan, the species baseline a care plan.
  let cure: Bool
  let phase: Phase
  var species: String? = nil
  /// The species page shows the plan at a glance only, without the details panel.
  var details: Bool = true
  var retry: (() -> Void)? = nil
  var applyToReminders: ((ScanCarePlan) -> Void)? = nil
  @State private var open = false
  @State private var showDetails = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        header
        if open {
          status.padding(.top, Space.lg).transition(.opacity)
        }
      }
      .padding(Space.lg)
      if open, showDetails, case .plan(let plan, _) = phase {
        let content = CarePlanContent(plan)
        if details, content.hasDetails {
          CarePlanDetails(content: content)
            .padding(.horizontal, Space.lg).padding(.top, Space.xs).padding(.bottom, Space.lg)
            .transition(.opacity)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("carePlan")
  }

  private var title: String { cure ? s.r("cure_plan_title") : s.r("care_plan_title") }

  private var subtitle: String {
    if case .plan(let plan, let offline) = phase {
      if offline { return s.r("care_plan_subtitle_offline") }
      return speciesLine(species ?? CarePlanContent.species(plan.species))
    }
    return speciesLine(species)
  }

  private func speciesLine(_ name: String?) -> String {
    guard let name = CarePlanContent.species(name) else { return s.r("care_plan_subtitle_unknown") }
    return s.r("care_plan_subtitle_species", name)
  }

  private var header: some View {
    Button {
      withAnimation(.easeOut(duration: 0.3)) { open.toggle() }
    } label: {
      HStack(spacing: Space.sm) {
        Icon("ic_care", size: 24).foregroundStyle(tone("primary"))
        VStack(alignment: .leading, spacing: 0) {
          Text(title).appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
          Text(subtitle).appFont(.captionRegular).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_down", size: 20).foregroundStyle(tone("primary"))
          .rotationEffect(.degrees(open ? 180 : 0))
      }
      .frame(minHeight: 48)
      .contentShape(RoundedRectangle(cornerRadius: Radius.sectionHeader, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      Text(s.r("species_info_toggle_content_description", title, open ? s.r("care_plan_collapse") : s.r("care_plan_expand"))))
  }

  @ViewBuilder private var status: some View {
    switch phase {
    case .loading:
      HStack(spacing: Space.md) {
        ProgressView().tint(tone("primary")).frame(width: 22, height: 22)
        Text(s.r("care_plan_loading")).appFont(.body).foregroundStyle(ink)
      }
    case .failed(let message):
      failure(message ?? s.r("care_plan_unavailable"), button: s.r("care_plan_retry"))
    case .awaitingScan:
      failure(s.r("care_plan_awaiting_scan"), button: s.r("care_plan_scan_now"))
    case .plan(let plan, _):
      filled(plan, CarePlanContent(plan))
    }
  }

  private func failure(_ text: String, button: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(text).appFont(.bodySmall).foregroundStyle(ink)
      if let retry {
        Button(action: retry) { Text(button) }.appButton(.outlined)
      }
    }
  }

  private func filled(_ plan: ScanCarePlan, _ c: CarePlanContent) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(spacing: 10) {
        HStack(alignment: .top, spacing: 10) {
          pill("ic_watering", s.r("care_plan_watering"), watering(c.watering))
          pill(
            "ic_treatment", s.r("care_plan_fertilising"), s.r("care_plan_fertilising_weeks", c.fertiliseWeeks))
        }
        HStack(alignment: .top, spacing: 10) {
          pill("ic_light", s.r("care_plan_light"), light(c.light))
          pill("ic_warning", s.r("care_plan_humidity"), c.humidity)
        }
      }
      if let note = c.note {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(s.r("care_plan_disease_note")).appFont(.caption).tracking(0.7).foregroundStyle(ink)
          Text(note).appFont(.body).foregroundStyle(ink).lineSpacing(3)
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone("surface_variant"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.top, Space.md)
      }
      Text(s.r("care_plan_follow_up", c.followUpDays)).appFont(.bodySmall).foregroundStyle(ink)
        .padding(.top, 10)
      if let applyToReminders {
        Button {
          applyToReminders(plan)
        } label: {
          ButtonLabel(s.r("care_plan_use_for_reminders"), icon: "ic_clock")
        }
        .appButton(.outlined)
        .padding(.top, 14)
      }
      if details, c.hasDetails {
        Button {
          withAnimation(.easeOut(duration: 0.3)) { showDetails.toggle() }
        } label: {
          HStack(spacing: Space.sm) {
            Text(showDetails ? s.r("care_plan_hide_details") : s.r("care_plan_show_details"))
              .appFont(.bodyMedium).foregroundStyle(ink)
            Icon(showDetails ? "ic_chevron_up" : "ic_chevron_down", size: 18)
              .foregroundStyle(tone("primary"))
          }
          .frame(minHeight: 48)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, Space.sm)
      }
    }
  }

  private func pill(_ icon: String, _ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: 6) {
        Icon(icon, size: 15).foregroundStyle(tone("primary"))
        Text(label).appFont(.captionCaps).foregroundStyle(ink).lineLimit(1)
      }
      Text(value.isEmpty ? "-" : value).appFont(size: 16, weight: .medium).foregroundStyle(ink)
    }
    .padding(.horizontal, 14).padding(.vertical, Space.md)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(tone("surface_variant"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .accessibilityElement(children: .combine)
  }

  private func watering(_ value: CarePlanContent.Watering) -> String {
    switch value {
    case .days(let days): return s.r("care_plan_watering_days", days)
    case .asNeeded: return s.r("care_plan_watering_as_needed")
    case .unknown: return "-"
    }
  }

  private func light(_ value: CarePlanContent.Light) -> String {
    switch value {
    case .low: return s.r("care_plan_light_low")
    case .medium: return s.r("care_plan_light_medium")
    case .bright: return s.r("care_plan_light_bright")
    case .direct: return s.r("care_plan_light_direct")
    }
  }
}

/// The details panel of the care plan (Android `care_plan_details.xml`): red flags, climate,
/// treatment, sanitation, isolation, setup, checkpoints and the season note.
struct CarePlanDetails: View {
  @EnvironmentObject var s: Store
  let content: CarePlanContent

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !content.redFlags.isEmpty { redFlags.padding(.top, 14) }
      if content.hasClimate { climate.padding(.top, 18) }
      if !content.treatment.isEmpty {
        checklist(s.r("care_plan_detail_treatment"), icon: "ic_treatment", items: content.treatment)
          .padding(.top, 20)
      }
      if !content.sanitation.isEmpty {
        checklist(s.r("care_plan_detail_sanitation"), icon: "ic_warning", items: content.sanitation)
          .padding(.top, 20)
      }
      if content.isolation { isolation.padding(.top, 14) }
      if !content.setup.isEmpty { setup.padding(.top, 20) }
      if !content.checkpoints.isEmpty { checkpoints.padding(.top, 20) }
      if let note = content.seasonNote {
        Text(note).appFont(.caption).italic().foregroundStyle(ink).padding(.top, Space.lg)
      }
    }
  }

  private func heading(_ text: String, icon: String, tint: Color = tone("primary")) -> some View {
    HStack(spacing: Space.sm) {
      Icon(icon, size: 16).foregroundStyle(tint)
      Text(text).appFont(.captionCaps).foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityAddTraits(.isHeader)
  }

  private var redFlags: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      heading(s.r("care_plan_detail_red_flags"), icon: "ic_warning", tint: tone("disease_red"))
      ForEach(content.redFlags.indices, id: \.self) { i in
        CarePlanBullet(text: content.redFlags[i], ink: tone("disease_red"))
      }
    }
    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("disease_red_bg"), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  private var climate: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let lux = content.lux {
        chip("ic_light", s.r("care_plan_light"), s.r("care_plan_lux_range", lux.min, lux.max))
      }
      if let range = content.humidityRange {
        chip(
          "ic_warning", s.r("care_plan_humidity"), s.r("care_plan_humidity_range", range.min, range.max))
      }
      if content.hasTemperature {
        chip("ic_treatment", s.r("care_plan_detail_temperature"), temperature)
      }
    }
  }

  private var temperature: String {
    var parts = [String]()
    if let day = content.temperatureDay { parts.append(s.r("care_plan_temp_day", day.0, day.1)) }
    if let night = content.temperatureNight {
      parts.append(s.r("care_plan_temp_night", night.0, night.1))
    }
    return parts.joined(separator: ", ")
  }

  private func chip(_ icon: String, _ label: String, _ value: String) -> some View {
    HStack(spacing: 10) {
      Icon(icon, size: 18).foregroundStyle(tone("primary"))
      VStack(alignment: .leading, spacing: 1) {
        Text(label).appFont(.captionCaps).foregroundStyle(ink)
        Text(value).appFont(size: 15, weight: .medium).foregroundStyle(ink)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Space.md).padding(.vertical, 10)
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
    .accessibilityElement(children: .combine)
  }

  private func checklist(_ title: String, icon: String, items: [String]) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      heading(title, icon: icon)
      ForEach(items.indices, id: \.self) { i in CarePlanBullet(text: items[i], ink: ink) }
    }
  }

  private var isolation: some View {
    HStack(spacing: Space.xs) {
      Icon("ic_warning", size: 14).foregroundStyle(tone("disease_red"))
      Text(s.r("care_plan_isolation_required")).appFont(.bodySmall)
        .foregroundStyle(tone("disease_red"))
    }
    .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
    .background(tone("disease_red_bg"), in: Capsule())
  }

  private var setup: some View {
    VStack(alignment: .leading, spacing: 0) {
      heading(s.r("care_plan_detail_setup"), icon: "ic_garden")
      ForEach(content.setup.indices, id: \.self) { i in
        let row = content.setup[i]
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(setupLabel(row.label)).appFont(.caption).foregroundStyle(ink)
          Text(setupValue(row.value)).appFont(size: 15).foregroundStyle(ink)
        }
        .padding(.top, Space.sm)
      }
    }
  }

  private func setupLabel(_ label: CarePlanContent.SetupLabel) -> String {
    switch label {
    case .placement: return s.r("care_plan_detail_placement")
    case .soilMix: return s.r("care_plan_detail_soil_mix")
    case .npk: return s.r("care_plan_detail_npk")
    case .fertiliseHowto: return s.r("care_plan_detail_fertilise_howto")
    case .wateringMethod: return s.r("care_plan_detail_watering_method")
    case .acclimation: return s.r("care_plan_detail_acclimation")
    }
  }

  private func setupValue(_ value: CarePlanContent.SetupValue) -> String {
    switch value {
    case .text(let text): return text
    case .fertiliseHowto: return s.r("care_plan_fertilise_howto_value")
    case .method(let method):
      switch method {
      case .bottomWater: return s.r("watering_method_bottom_water")
      case .bottomWaterSoak: return s.r("watering_method_bottom_water_soak")
      case .letTopInchDry: return s.r("watering_method_let_top_inch_dry")
      case .soakAndDrain: return s.r("watering_method_soak_and_drain")
      case .text(let text): return text
      }
    }
  }

  private var checkpoints: some View {
    VStack(alignment: .leading, spacing: 0) {
      heading(s.r("care_plan_detail_checkpoints"), icon: "ic_clock")
      ForEach(content.checkpoints.indices, id: \.self) { i in
        let point = content.checkpoints[i]
        HStack(spacing: Space.md) {
          Text(s.r("care_plan_day_badge", point.day)).appFont(.bodySmall)
            .foregroundStyle(tone("on_primary"))
            .padding(.horizontal, Space.sm).padding(.vertical, 5)
            .frame(minWidth: 42)
            .background(tone("primary"), in: Capsule())
          Text(point.text).appFont(size: 15).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, Space.sm)
      }
    }
  }
}

/// One bullet of a care plan list: Android writes the bullet into the text; here it is a dot.
struct CarePlanBullet: View {
  let text: String
  let ink: Color

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Circle().fill(ink).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { d in
        d[.bottom] + 4
      }
      .accessibilityHidden(true)
      Text(text).appFont(size: 15).foregroundStyle(ink).lineSpacing(4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
