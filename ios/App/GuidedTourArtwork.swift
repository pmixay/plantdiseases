import SwiftUI
import UIKit

/// Retains the approved v4 artwork and moves only the local details, in source-image
/// coordinates. Reduce Motion, VoiceOver and inactive scenes use a static image.
struct GuidedTourArtwork: View {
  let name: String
  let animate: Bool
  @State private var start = Date()

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate)) { frame in
      Canvas { context, size in
        guard let image = Self.image(named: name), size.width > 0, size.height > 0 else { return }
        let photo = Image(uiImage: image)
        let bounds = CGRect(origin: .zero, size: image.size)
        let crop = max(size.width / bounds.width, size.height / bounds.height)
        var drawing = context
        drawing.translateBy(
          x: (size.width - bounds.width * crop) * (name == "tour_window.webp" ? 0.17 : 0.5),
          y: (size.height - bounds.height * crop) * 0.5)
        drawing.scaleBy(x: crop, y: crop)
        drawing.draw(photo, in: bounds)
        guard animate else { return }
        let time = max(0, frame.date.timeIntervalSince(start) * 1000)
          .truncatingRemainder(dividingBy: 6000)
        if name == "tour_window.webp" {
          sleeping(drawing, photo: photo, bounds: bounds, time: time)
        } else if name == "tour_worry.webp" || name == "tour_relief.webp" {
          glance(drawing, time: time)
        }
      }
    }
    .clipped()
  }

  private static let photos = NSCache<NSString, UIImage>()

  private static func image(named name: String) -> UIImage? {
    let key = name as NSString
    if let image = photos.object(forKey: key) { return image }
    guard let image = UIImage(named: name) ?? Bundle.main.path(forResource: name, ofType: nil)
      .flatMap({ UIImage(contentsOfFile: $0) }) else { return nil }
    photos.setObject(image, forKey: key)
    return image
  }

  private func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
  private func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

  private func sleeping(_ drawing: GraphicsContext, photo: Image, bounds: CGRect, time: Double) {
    let breath = CGFloat(0.5 - 0.5 * cos(time * .pi / 1500))
    let chest = Path { path in
      path.move(to: p(566, 389))
      path.addCurve(to: p(784, 435), control1: p(608, 351), control2: p(714, 335))
      path.addLine(to: p(773, 461))
      path.addQuadCurve(to: p(566, 389), control: p(667, 409))
      path.closeSubpath()
    }
    var breathing = drawing
    breathing.clip(to: chest)
    breathing.translateBy(x: 0, y: -7 * breath)
    breathing.draw(photo, in: bounds)

    // Same 650 ms flick, 7.5 degree pivot and soft mask as LivingIllustration.kt.
    let elapsed = time - 1650
    if elapsed > 0 && elapsed < 650 {
      let t = elapsed <= 210 ? elapsed / 210 : (650 - elapsed) / 440
      var ear = drawing
      ear.translateBy(x: 546, y: 396)
      ear.rotate(by: .degrees(7.5 * smooth(t)))
      ear.translateBy(x: -546, y: -396)
      ear.drawLayer { layer in
        let patch = Path(CGRect(x: 518, y: 342, width: 60, height: 60))
        layer.clip(to: patch)
        layer.draw(photo, in: bounds)
        layer.blendMode = .destinationIn
        layer.fill(
          patch,
          with: .radialGradient(
            Gradient(stops: [
              .init(color: .black, location: 0),
              .init(color: .black, location: 0.59),
              .init(color: .clear, location: 1),
            ]),
            center: p(548, 372), startRadius: 0, endRadius: 30))
      }
    }

    for i in 0..<3 {
      let n = CGFloat(i)
      let whisker = Path { path in
        path.move(to: p(578, 478 + n * 3))
        path.addQuadCurve(to: p(646, 448 + n * 12 - 6 * breath), control: p(613, 452 + 10 * n))
      }
      drawing.stroke(
        whisker, with: .color(Color(red: 1, green: 0.945, blue: 0.812).opacity(0.73)),
        style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
    }
  }

  private func glance(_ drawing: GraphicsContext, time: Double) {
    let t: Double
    switch time {
    case ..<1140: t = 0
    case ..<1450: t = (time - 1140) / 310
    case ..<3160: t = 1
    case ..<3560: t = (3560 - time) / 400
    default: t = 0
    }
    let shift = CGFloat(smooth(t))
    var eye = drawing
    if name == "tour_worry.webp" {
      eye.translateBy(x: 570, y: 450)
      eye.scaleBy(x: 0.5, y: 0.5)
      iris(eye, lid: Path { path in
        path.move(to: p(150, 147))
        path.addQuadCurve(to: p(246, 197), control: p(205, 170))
        path.addCurve(to: p(150, 169), control1: p(228, 221), control2: p(151, 212))
        path.closeSubpath()
      }, x: 179, y: 177, r: 27, shift: shift)
      iris(eye, lid: Path { path in
        path.move(to: p(384, 235))
        path.addQuadCurve(to: p(492, 280), control: p(443, 262))
        path.addCurve(to: p(384, 235), control1: p(449, 325), control2: p(360, 285))
        path.closeSubpath()
      }, x: 411, y: 264, r: 28, shift: shift)
    } else {
      eye.translateBy(x: 665, y: 230)
      eye.scaleBy(x: 0.5, y: 0.5)
      iris(eye, lid: Path { path in
        path.move(to: p(211, 160))
        path.addQuadCurve(to: p(284, 199), control: p(261, 174))
        path.addCurve(to: p(211, 160), control1: p(260, 206), control2: p(208, 205))
        path.closeSubpath()
      }, x: 233, y: 181, r: 20, shift: shift)
      iris(eye, lid: Path { path in
        path.move(to: p(385, 222))
        path.addQuadCurve(to: p(470, 246), control: p(430, 230))
        path.addCurve(to: p(385, 222), control1: p(446, 270), control2: p(374, 258))
        path.closeSubpath()
      }, x: 408, y: 239, r: 21, shift: shift)
    }
  }

  private func iris(_ drawing: GraphicsContext, lid: Path, x: CGFloat, y: CGFloat, r: CGFloat, shift: CGFloat) {
    var eye = drawing
    eye.clip(to: lid)
    eye.fill(lid, with: .color(Color(red: 1, green: 0.902, blue: 0.761)))
    eye.translateBy(x: x + r * 0.32 * shift, y: y + r * 0.11 * shift)
    eye.rotate(by: .degrees(-18))
    eye.fill(
      Path(ellipseIn: CGRect(x: -r, y: -1.38 * r, width: 2 * r, height: 2.76 * r)),
      with: .color(Color(red: 0.286, green: 0.149, blue: 0.086)))
    eye.fill(
      Path(ellipseIn: CGRect(x: -0.81 * r, y: -0.75 * r, width: 1.44 * r, height: 1.44 * r)),
      with: .color(Color(red: 0.176, green: 0.098, blue: 0.059)))
    eye.fill(
      Path(ellipseIn: CGRect(x: -0.405 * r, y: -0.455 * r, width: 0.25 * r, height: 0.25 * r)),
      with: .color(Color(red: 1, green: 0.871, blue: 0.675).opacity(0.80)))
  }
}
