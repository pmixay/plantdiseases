import SwiftUI

/// The light meter (activity_light_meter.xml, LightMeterActivity): the live lux gauge
/// (number, verdict, log-scaled bar and its ticks), the plant's light needs with the session
/// peak, a tip, and, because an iPhone has no ambient light sensor that apps may read, the
/// no-sensor note and the camera picture Android shows on phones without one. The reading is
/// derived from the camera's automatic exposure (aperture, exposure time, ISO and how far the
/// picture is from the exposure target), so it is an estimate, as Android's camera fallback
/// is. The plant type comes from the species names when they are given.
struct LightMeterView: View {
  @EnvironmentObject var s: Store
  var scientificName: String? = nil
  var commonName: String? = nil

  @StateObject private var camera = ScannerCamera()
  @State private var lux: Double = 0
  @State private var peak: Double = 0
  @State private var measured = false

  private var type: WateringType {
    LightMeterMath.type(scientific: scientificName, common: commonName)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        gauge.padding(.bottom, Space.lg)
        Text(s.r("light_needs_header")).appFont(.body).foregroundStyle(ink)
        needs.padding(.top, Space.md).padding(.bottom, Space.lg)
        tip
        noSensor.padding(.top, Space.md)
        picture.padding(.top, Space.md)
      }
      .padding(.horizontal, Space.lg)
      .padding(.top, Space.lg)
      .padding(.bottom, Space.xl3)
    }
    .pageTitle(s.r("light_meter"))
    .onAppear { open() }
    .onDisappear { camera.stop() }
    .task { await sample() }
  }

  // MARK: pieces

  private var verdict: LightMeterMath.Verdict { LightMeterMath.verdict(lux, type) }

  private var verdictText: String {
    switch verdict {
    case .dark: return s.r("light_too_dark")
    case .ideal: return s.r("light_ideal")
    case .bright: return s.r("light_too_bright")
    }
  }

  private var verdictTone: Color {
    switch verdict {
    case .dark: return tone("disease_red")
    case .ideal: return tone("primary")
    case .bright: return tone("warning_amber")
    }
  }

  /// The status line: the verdict, or why there is no reading.
  private var status: (text: String, color: Color)? {
    if !s.demo && camera.access == .denied {
      return (s.r("camera_permission_needed"), tone("disease_red"))
    }
    if camera.failed { return (s.r("camera_error"), tone("disease_red")) }
    return measured ? (verdictText, verdictTone) : nil
  }

  private var gauge: some View {
    VStack(spacing: 0) {
      Text(measured ? LightMeterMath.luxText(lux, russian: s.russian) : s.r("light_measuring"))
        .appFont(size: 64, weight: .medium).foregroundStyle(tone("primary"))
        .lineLimit(1).minimumScaleFactor(0.4)
        .accessibilityIdentifier("lightLux")
      Text(s.r("light_lux")).appFont(size: 18).foregroundStyle(ink)
        .padding(.top, -4)
      Text(status?.text ?? " ")
        .appFont(size: TextSize.titleSmall, weight: .medium)
        .foregroundStyle(status?.color ?? ink)
        .padding(.top, Space.sm)
      LightMeterBar(fraction: LightMeterMath.fraction(lux)).padding(.top, Space.lg)
      LightMeterTicks().padding(.top, Space.xs)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Space.xl2).padding(.top, Space.xl3).padding(.bottom, Space.xl2)
    .lightMeterCard(corner: Radius.lg)
  }

  private var needs: some View {
    let band = LightMeterMath.range(type)
    let name = s.lightMeterTypeName(type)
    return VStack(alignment: .leading, spacing: Space.xs) {
      Text(
        measured
          ? s.r("light_ideal_range_with_peak", name, band.lowerBound, band.upperBound, Int(peak))
          : s.r("light_ideal_range", name, band.lowerBound, band.upperBound)
      )
      .appFont(size: 15, weight: .medium).foregroundStyle(ink)
      if measured {
        Text(verdictText).appFont(.bodySmall).foregroundStyle(ink)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
    .lightMeterCard(corner: Radius.md)
  }

  private var tipText: String {
    switch verdict {
    case .dark where measured: return s.r("light_tip_dark")
    case .bright where measured: return s.r("light_tip_bright")
    default: return s.r("light_tip_ideal")
    }
  }

  private var tip: some View {
    HStack(spacing: Space.md) {
      Icon("ic_light", size: 24).foregroundStyle(tone("primary"))
      Text(tipText).appFont(.body).foregroundStyle(ink)
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(minHeight: 64)
    .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
    .lightMeterCard(corner: Radius.md)
  }

  private var noSensor: some View {
    Text(s.r("light_no_sensor"))
      .appFont(.body).foregroundStyle(ink)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(Space.xl)
      .lightMeterCard(corner: Radius.md)
  }

  private var picture: some View {
    ScannerPreview(camera: camera, gestures: false)
      .frame(height: 180)
      .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
      )
      .accessibilityHidden(true)
  }

  // MARK: reading

  private func open() {
    guard !s.demo else { return }
    camera.refreshAccess()
    if camera.access == .unknown {
      Task {
        await camera.requestAccess()
        camera.start(photos: false)
      }
    } else {
      camera.start(photos: false)
    }
  }

  /// A new reading every 450 ms while the screen shows, smoothed as Android smooths it.
  private func sample() async {
    while !Task.isCancelled {
      if let reading = camera.exposureLux() {
        lux = LightMeterMath.smoothed(previous: lux, sample: reading)
        peak = max(peak, lux)
        measured = true
      }
      try? await Task.sleep(nanoseconds: 450_000_000)
    }
  }
}

/// The gauge bar: 12pt high, 6pt corners, `card_stroke` track and `primary` fill.
struct LightMeterBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(tone("card_stroke"))
        Capsule().fill(tone("primary"))
          .frame(width: geo.size.width * CGFloat(min(1, max(0, fraction))))
      }
    }
    .frame(height: 12)
    .animation(.easeOut(duration: 0.3), value: fraction)
    .accessibilityHidden(true)
  }
}

/// The ticks under the gauge (1, 10, 100, 1k, 10k, 30k), 12 bold, placed as Android's
/// `buildScaleBar` places them.
struct LightMeterTicks: View {
  var body: some View {
    LightMeterTickRow(
      fractions: LightMeterMath.ticks.map { LightMeterMath.fraction(Double($0)) }
    ) {
      ForEach(LightMeterMath.ticks, id: \.self) { (lux: Int) in
        Text(LightMeterMath.tickLabel(lux)).appFont(.caption).foregroundStyle(ink).fixedSize()
      }
    }
    .accessibilityHidden(true)
  }
}

/// Android's scale row: a label follows the one before it after a gap that is its share,
/// by log distance, of the width the labels leave free. Labels line up with the bar and
/// never run into each other, however close two ticks are.
struct LightMeterTickRow: Layout {
  let fractions: [Double]

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    return CGSize(width: proposal.width ?? 0, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let free = max(0, bounds.width - sizes.map(\.width).reduce(0, +))
    let whole = max(fractions.last ?? 1, 0.0001)
    var used: CGFloat = 0
    for index in subviews.indices {
      let share = index < fractions.count ? CGFloat(fractions[index] / whole) : 1
      subviews[index].place(
        at: CGPoint(x: bounds.minX + used + free * share, y: bounds.minY),
        proposal: ProposedViewSize(sizes[index]))
      used += sizes[index].width
    }
  }
}

extension View {
  /// The light meter's and water calculator's cards: `surface`, the `card_stroke` hairline,
  /// no elevation.
  func lightMeterCard(corner: CGFloat) -> some View {
    background(tone("surface"), in: RoundedRectangle(cornerRadius: corner, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: corner, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
      )
  }
}

extension Store {
  /// The plant type's name as both tools show it (`light_species_*`).
  func lightMeterTypeName(_ type: WateringType) -> String {
    switch type {
    case .general: return self.r("light_species_general")
    case .succulent: return self.r("light_species_succulent")
    case .tropical: return self.r("light_species_tropical")
    case .fern: return self.r("light_species_fern")
    case .vegetable: return self.r("light_species_vegetable")
    }
  }
}
