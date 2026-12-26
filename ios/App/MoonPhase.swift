import SwiftUI

/// The Moon at a point of its cycle (Android MoonPhaseView): a soft glow, the dark disc,
/// the lit part in a warm gradient with a few fixed maria, and a faint rim. The lit part is
/// bounded by the right limb and the terminator, a half ellipse; it is mirrored for the
/// waning half. A change of phase animates along the shorter way round the cycle.
struct MoonPhaseView: View {
  /// 0 new, 0.25 first quarter, 0.5 full, 0.75 last quarter.
  let cycle: Double
  var size: CGFloat = 96
  /// The cycle drawn, unwrapped so an animation can cross the 0/1 seam.
  @State private var shown: Double?

  /// Normalised centre x, centre y and radius of the maria, as on Android.
  private static let maria: [(CGFloat, CGFloat, CGFloat)] = [
    (-0.30, -0.28, 0.26), (0.10, -0.42, 0.16), (0.26, -0.10, 0.22), (-0.12, 0.14, 0.30),
    (0.34, 0.30, 0.18), (-0.40, 0.34, 0.14), (0.02, 0.48, 0.12),
  ]

  var body: some View {
    let r = size / 2 - 1.5
    let value = shown ?? cycle
    ZStack {
      Circle()
        .fill(
          RadialGradient(
            colors: [tone("moon_glow"), Color.clear], center: .center, startRadius: 0,
            endRadius: 1.22 * r)
        )
        .frame(width: 2.44 * r, height: 2.44 * r)
      Circle().fill(tone("moon_dark")).frame(width: 2 * r, height: 2 * r)
      lit(r)
        .frame(width: 2 * r, height: 2 * r)
        .mask { MoonLitShape(cycle: value) }
      MoonLitShape(cycle: value)
        .stroke(tone("moon_lit_lo").opacity(90.0 / 255.0), lineWidth: 1)
        .frame(width: 2 * r, height: 2 * r)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
    .onChange(of: cycle) { old, target in
      let from = shown ?? old
      var end = target
      if target - from > 0.5 { end = target - 1 }
      if from - target > 0.5 { end = target + 1 }
      withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.52)) { shown = end }
    }
  }

  /// The lit face: Android's off-centre radial gradient and the maria at 26/255 alpha.
  private func lit(_ r: CGFloat) -> some View {
    ZStack {
      Rectangle().fill(
        RadialGradient(
          colors: [tone("moon_lit_hi"), tone("moon_lit_lo")],
          center: UnitPoint(x: 0.5 - 0.14, y: 0.5 - 0.14), startRadius: 0, endRadius: 1.35 * r))
      ForEach(0..<MoonPhaseView.maria.count, id: \.self) { i in
        let spot = MoonPhaseView.maria[i]
        Circle().fill(tone("moon_mare").opacity(26.0 / 255.0))
          .frame(width: 2 * spot.2 * r, height: 2 * spot.2 * r)
          .offset(x: spot.0 * r, y: spot.1 * r)
      }
    }
  }
}

/// The lit part of the disc for a cycle position, drawn lit-on-the-right and mirrored for
/// the waning half. The terminator's half-width is `cos(2 pi cycle)` of the radius: positive
/// bulges right (a crescent), negative left (gibbous).
struct MoonLitShape: Shape {
  var cycle: Double

  var animatableData: Double {
    get { cycle }
    set { cycle = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let r = min(rect.width, rect.height) / 2
    let cx = rect.midX
    let cy = rect.midY
    let phase = ((cycle.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1)
    let f = cos(2 * Double.pi * phase)
    let waning = phase >= 0.5
    func x(_ value: Double) -> CGFloat { waning ? 2 * cx - CGFloat(value) : CGFloat(value) }
    var path = Path()
    let steps = 48
    // The right limb, from the top through 3 o'clock to the bottom.
    for i in 0...steps {
      let t = -Double.pi / 2 + Double.pi * Double(i) / Double(steps)
      let point = CGPoint(x: x(Double(cx) + Double(r) * cos(t)), y: cy + r * CGFloat(sin(t)))
      if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    // The terminator back from the bottom to the top.
    for i in 0...steps {
      let t = Double.pi / 2 - Double.pi * Double(i) / Double(steps)
      let half = max(abs(f) * Double(r), 0.01) * (f >= 0 ? 1 : -1)
      path.addLine(to: CGPoint(x: x(Double(cx) + half * cos(t)), y: cy + r * CGFloat(sin(t))))
    }
    path.closeSubpath()
    return path
  }
}
