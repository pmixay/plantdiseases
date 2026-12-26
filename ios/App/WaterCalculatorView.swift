import SwiftUI

/// The water calculator (activity_water_calculator.xml, WaterCalculatorActivity): the result
/// card (millilitres per watering, the interval and a tip for the plant type), then one card
/// of inputs (pot diameter slider, plant type, light at its spot, season) and the
/// disclaimer. A transparent estimate with no sensor and no network (WateringAdvice). The
/// plant type comes from the species names when they are given and stays changeable; the
/// season starts from the month and the hemisphere.
struct WaterCalculatorView: View {
  @EnvironmentObject var s: Store
  var scientificName: String? = nil
  var commonName: String? = nil

  @State private var pot = WateringAdvice.defaultPot
  @State private var type: WateringType = .general
  @State private var light: WateringLight = .medium
  @State private var dormant = Hemisphere.defaultDormant(
    southern: Hemisphere.isSouthern(), month: Calendar.current.component(.month, from: Date()))
  @State private var preset = false

  private var estimate: WateringAdvice.Estimate {
    WateringAdvice.estimate(potDiameter: pot, type: type, light: light, dormant: dormant)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        result.padding(.bottom, Space.lg)
        inputs
        Text(s.r("water_calc_disclaimer"))
          .appFont(.bodySmall).foregroundStyle(ink)
          .lineSpacing(2)
          .padding(.top, Space.md)
      }
      .padding(.horizontal, Space.gutter)
      .padding(.top, Space.lg)
      .padding(.bottom, Space.xl3)
    }
    .pageTitle(s.r("water_calc"))
    .onAppear {
      guard !preset else { return }
      preset = true
      type = LightMeterMath.type(scientific: scientificName, common: commonName)
    }
  }

  // MARK: pieces

  private var tip: String {
    switch type {
    case .succulent: return s.r("water_calc_tip_succulent")
    case .fern: return s.r("water_calc_tip_fern")
    default: return s.r("water_calc_tip_general")
    }
  }

  private var result: some View {
    VStack(spacing: 0) {
      HStack(alignment: .lastTextBaseline, spacing: 6) {
        Text(verbatim: String(estimate.milliliters))
          .appFont(size: 64, weight: .medium).foregroundStyle(tone("primary"))
          .accessibilityIdentifier("waterAmount")
        Text(s.r("water_calc_result_unit")).appFont(size: 18).foregroundStyle(ink)
      }
      Text(s.rq("water_calc_every_days", estimate.days))
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, Space.xs)
      Hairline().padding(.vertical, Space.md)
      HStack(spacing: Space.md) {
        Icon("ic_watering", size: 22).foregroundStyle(tone("primary"))
        Text(tip).appFont(.body).foregroundStyle(ink)
          .lineSpacing(3)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Space.xl2).padding(.top, Space.xl3).padding(.bottom, Space.xl2)
    .lightMeterCard(corner: Radius.lg)
  }

  private var inputs: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        label(s.r("water_calc_pot_size"))
        Spacer()
        Text(s.r("water_calc_pot_value", pot))
          .appFont(size: 15, weight: .medium).foregroundStyle(tone("primary"))
      }
      Slider(
        value: Binding(
          get: { Double(pot) },
          set: { (value: Double) in pot = Int(value.rounded()) }),
        in: Double(WateringAdvice.minPot)...Double(WateringAdvice.maxPot), step: 1
      )
      .tint(tone("primary"))
      .accessibilityLabel(Text(s.r("water_calc_pot_size")))
      .accessibilityValue(Text(s.r("water_calc_pot_value", pot)))
      .padding(.top, Space.xs)

      label(s.r("water_calc_plant_type")).padding(.top, Space.sm)
      ChipFlow {
        ForEach(WateringType.allCases, id: \.self) { (option: WateringType) in
          FilterChip(s.lightMeterTypeName(option), selected: type == option) { type = option }
        }
      }
      .padding(.top, Space.xs)

      label(s.r("water_calc_light")).padding(.top, Space.md)
      ChipFlow {
        ForEach(WateringLight.allCases, id: \.self) { (option: WateringLight) in
          FilterChip(lightName(option), selected: light == option) { light = option }
        }
      }
      .padding(.top, Space.xs)

      label(s.r("water_calc_season")).padding(.top, Space.md)
      ChipFlow {
        FilterChip(s.r("water_calc_season_growing"), selected: !dormant) { dormant = false }
        FilterChip(s.r("water_calc_season_dormant"), selected: dormant) { dormant = true }
      }
      .padding(.top, Space.xs)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .lightMeterCard(corner: Radius.md)
  }

  private func label(_ text: String) -> some View {
    Text(text).appFont(size: 15, weight: .medium).foregroundStyle(ink)
  }

  private func lightName(_ option: WateringLight) -> String {
    switch option {
    case .low: return s.r("water_calc_light_low")
    case .medium: return s.r("water_calc_light_medium")
    case .bright: return s.r("water_calc_light_bright")
    }
  }
}
