import SwiftUI
import UIKit

/// The analysis screen (activity_analysis.xml, AnalysisActivity): the cropped photo in a
/// 240pt card, the scanning animation with "Analyzing..." under it, and Cancel at the bottom.
/// A blurry photo asks first (the same blur gate as the server). A failure replaces the
/// animation with Android's error panel and Retry. An accepted answer is saved and opens the
/// result screen; `close` then takes the scanner back to the camera.
struct AnalysisView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  let jpeg: Data
  /// Run Aqua on the phone (offline with the model installed).
  var local: Bool = false
  /// A lost connection may fall back to Aqua. A plant's own scan says no: Android's plant
  /// camera always asks the server and shows the no-network error instead.
  var allowFallback: Bool = true
  let close: () -> Void

  @State private var askBlurry = false
  @State private var failure: (title: String, detail: String)?
  @State private var work: Task<Void, Never>?
  @State private var started = false

  var body: some View {
    VStack(spacing: 0) {
      preview.padding(.top, 80)
      if let failure {
        errorPanel(failure).padding(.top, Space.xl3)
      } else {
        loading.padding(.top, Space.xl3)
      }
      Spacer(minLength: Space.lg)
      Button(action: cancel) { Text(s.r("cancel")) }
        .appButton(.text)
        .accessibilityIdentifier("analysisCancel")
        .padding(.bottom, Space.xl3)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(tone("background").ignoresSafeArea())
    .alert(s.r("blurry_photo_title"), isPresented: $askBlurry) {
      Button(s.r("continue_anyway")) { start() }
      Button(s.r("cancel"), role: .cancel) { close() }
    } message: {
      Text(s.r("blurry_photo_message"))
    }
    .task {
      guard !started else { return }
      started = true
      if s.looksBlurry(jpeg) {
        askBlurry = true
      } else {
        start()
      }
    }
    .onDisappear { work?.cancel() }
  }

  // MARK: pieces

  @ViewBuilder private var preview: some View {
    Group {
      if let image = UIImage(data: jpeg) {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        PhotoPlaceholder()
      }
    }
    .frame(width: 240, height: 240)
    .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    .shadow(color: Color.black.opacity(0.12), radius: 8, y: 2)
    .accessibilityLabel(Text(s.r("analyzing")))
  }

  private var loading: some View {
    VStack(spacing: 0) {
      AnalysisScanningMark().frame(width: 120, height: 120)
      Text(s.r("analyzing"))
        .appFont(size: TextSize.title, weight: .medium).foregroundStyle(ink)
        .padding(.top, Space.xl2)
        .accessibilityIdentifier("analyze")
      Text(s.r("analyzing_detail"))
        .appFont(.body).foregroundStyle(ink)
        .padding(.top, Space.sm)
    }
    .multilineTextAlignment(.center)
  }

  private func errorPanel(_ failure: (title: String, detail: String)) -> some View {
    VStack(spacing: 0) {
      Icon("ic_error", size: 56).foregroundStyle(tone("disease_red"))
      Text(failure.title)
        .appFont(size: TextSize.titleSmall, weight: .medium)
        .foregroundStyle(tone("disease_red"))
        .padding(.top, Space.lg)
      Text(failure.detail)
        .appFont(.bodySmall).foregroundStyle(ink)
        .frame(width: 280)
        .padding(.top, Space.sm)
      Button(action: start) { Text(s.r("retry")) }
        .appButton(.filled)
        .accessibilityIdentifier("retry")
        .padding(.top, Space.xl)
    }
    .multilineTextAlignment(.center)
  }

  // MARK: actions

  private func start() {
    failure = nil
    work?.cancel()
    let photo = jpeg
    let onPhone = local
    let fallback = allowFallback
    work = Task {
      do {
        guard UIImage(data: photo) != nil else { throw AnalysisImageUnreadable() }
        try await s.runScan(photo, local: onPhone, allowFallback: fallback)
        if Task.isCancelled { return }
        close()
      } catch is CancellationError {
        return
      } catch {
        if Task.isCancelled { return }
        show(error)
      }
    }
  }

  private func show(_ error: Error) {
    let kind = AnalysisFailure.of(error)
    if let names = kind.resources {
      failure = (s.r(names.title), s.r(names.detail))
    } else {
      // A used-up allowance: the limit's own title and text here, and the app-wide limit
      // dialog on top, as Android shows both.
      let problem = session.problem(error, .analysis)
      failure = (problem.title(s), problem.detail(s))
      s.report(error)
    }
  }

  private func cancel() {
    work?.cancel()
    close()
  }
}

/// The scanning animation of the analysis screen (res/raw/analysis_scanning.json), drawn in
/// SwiftUI: a dashed outer ring turning and breathing, a dashed inner ring turning the other
/// way, a leaf in the middle and a scan line sweeping over it, a four-second loop. Still when
/// the system asks for reduced motion.
struct AnalysisScanningMark: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(paused: reduceMotion)) { context in
      let seconds = context.date.timeIntervalSinceReferenceDate
      let t = reduceMotion ? 0 : seconds.truncatingRemainder(dividingBy: 4) / 4
      AnalysisScanningFrame(phase: t)
    }
    .accessibilityHidden(true)
  }
}

/// One frame of `AnalysisScanningMark` at `phase` 0...1, on the animation's 200 x 200 canvas
/// scaled to the frame.
struct AnalysisScanningFrame: View {
  let phase: Double

  var body: some View {
    GeometryReader { geo in
      let unit = min(geo.size.width, geo.size.height) / 200
      let breath = sin(phase * Double.pi)
      ZStack {
        Circle()
          .stroke(
            tone("primary_dark"),
            style: StrokeStyle(lineWidth: 3 * unit, dash: [15 * unit, 10 * unit]))
          .frame(width: 140 * unit, height: 140 * unit)
          .opacity(0.4)
          .scaleEffect(1 + 0.1 * breath)
          .rotationEffect(.degrees(360 * phase))
        Circle()
          .stroke(
            tone("primary"),
            style: StrokeStyle(lineWidth: 2.5 * unit, dash: [12 * unit, 8 * unit]))
          .frame(width: 100 * unit, height: 100 * unit)
          .opacity(0.6)
          .rotationEffect(.degrees(-360 * phase))
        AnalysisLeafShape(unit: unit)
          .scaleEffect(0.9 + 0.1 * breath)
        RoundedRectangle(cornerRadius: unit)
          .fill(tone("primary_dark"))
          .frame(width: 70 * unit, height: 2 * unit)
          .opacity(sweepOpacity)
          .offset(y: sweepOffset * unit)
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
  }

  /// The scan line goes down over the first half, blinks, and goes down again.
  private var sweepOffset: Double {
    let half = phase < 0.5 ? phase / 0.5 : (phase - 0.5) / 0.5
    return -35 + 70 * half
  }

  private var sweepOpacity: Double {
    abs(phase - 0.5) < 0.04 ? 0 : 0.8
  }
}

/// The leaf of the scanning animation with its midrib and two veins.
struct AnalysisLeafShape: View {
  let unit: Double

  var body: some View {
    ZStack {
      leaf.fill(tone("primary"))
      veins.stroke(tone("primary_dark"), lineWidth: 1.5 * unit)
    }
    .frame(width: 60 * unit, height: 60 * unit)
  }

  private func p(_ x: Double, _ y: Double) -> CGPoint {
    CGPoint(x: (30 + x) * unit, y: (30 + y) * unit)
  }

  private var leaf: Path {
    Path { path in
      path.move(to: p(0, -30))
      path.addQuadCurve(to: p(-20, -10), control: p(-12, -26))
      path.addQuadCurve(to: p(-18, 15), control: p(-25, 2))
      path.addQuadCurve(to: p(0, 30), control: p(-10, 28))
      path.addQuadCurve(to: p(18, 15), control: p(10, 28))
      path.addQuadCurve(to: p(20, -10), control: p(25, 2))
      path.addQuadCurve(to: p(0, -30), control: p(12, -26))
      path.closeSubpath()
    }
  }

  private var veins: Path {
    Path { path in
      path.move(to: p(0, -20))
      path.addLine(to: p(0, 22))
      path.move(to: p(0, -5))
      path.addLine(to: p(-10, 5))
      path.move(to: p(0, 3))
      path.addLine(to: p(10, 12))
    }
  }
}
