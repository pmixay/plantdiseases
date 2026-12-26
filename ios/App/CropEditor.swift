import SwiftUI
import UIKit

/// The crop screen (activity_crop.xml, CropActivity, CropImageView): the photo fitted on the
/// page background, a free-form crop frame with rule-of-thirds guides, a dark scrim outside
/// it and green corner and edge handles, and one floating glass panel at the bottom with
/// Cancel, Rotate and Done. Done hands over the cropped photo as a fresh JPEG (quality 90,
/// no metadata).
struct CropEditor: View {
  @EnvironmentObject var s: Store
  let done: (Data) -> Void
  let cancel: () -> Void

  @State private var picture: UIImage
  /// The crop as fractions of the photo: 0...1 on both axes.
  @State private var crop = CropFrame(left: 0, top: 0, right: 1, bottom: 1)
  @State private var handle: CropHandle = .none
  @State private var last: CGSize = .zero
  @State private var saving = false
  @State private var toast: String?

  init(image: UIImage, done: @escaping (Data) -> Void, cancel: @escaping () -> Void) {
    _picture = State(initialValue: CropEditor.upright(image, maxEdge: 2048))
    self.done = done
    self.cancel = cancel
  }

  var body: some View {
    GeometryReader { geo in
      let image = imageFrame(in: geo.size)
      ZStack(alignment: .topLeading) {
        tone("background")
        Image(uiImage: picture).resizable()
          .frame(width: image.width, height: image.height)
          .offset(x: image.left, y: image.top)
          .accessibilityHidden(true)
        CropOverlay(image: image, crop: view(crop, in: image))
      }
      .contentShape(Rectangle())
      .gesture(dragGesture(image: image))
    }
    .overlay(alignment: .bottom) { panel.padding(.bottom, Space.xl) }
    .background(tone("background").ignoresSafeArea())
    .snackbar($toast)
  }

  // MARK: pieces

  /// The floating panel: Cancel and Rotate in ink, Done filled `primary`, 52pt each, 16 apart.
  private var panel: some View {
    HStack(spacing: Space.lg) {
      Button(action: cancel) {
        Icon("ic_close", size: 24).foregroundStyle(ink).frame(width: 52, height: 52)
      }
      .accessibilityLabel(Text(s.r("crop_action_cancel")))
      .accessibilityIdentifier("cropCancel")
      Button(action: rotate) {
        Icon("ic_rotate", size: 24).foregroundStyle(ink).frame(width: 52, height: 52)
      }
      .accessibilityLabel(Text(s.r("crop_action_rotate")))
      .accessibilityIdentifier("cropRotate")
      Button(action: save) {
        Icon("ic_check", size: 24).foregroundStyle(tone("on_primary"))
          .frame(width: 52, height: 52)
          .background(tone("primary"), in: Circle())
      }
      .accessibilityLabel(Text(s.r("crop_action_done")))
      .accessibilityIdentifier("cropDone")
    }
    .buttonStyle(.plain)
    .disabled(saving)
    .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
    .glassCapsule()
  }

  /// The space the photo is fitted into: 16 from the sides and the top, 104 kept free at the
  /// bottom for the panel.
  private func imageFrame(in size: CGSize) -> CropFrame {
    let space = CropFrame(
      left: Space.lg, top: Space.lg, right: Double(size.width) - Space.lg,
      bottom: Double(size.height) - 104)
    return CropGeometry.fit(
      imageWidth: Double(picture.size.width), imageHeight: Double(picture.size.height), into: space)
  }

  private func view(_ fraction: CropFrame, in image: CropFrame) -> CropFrame {
    CropFrame(
      left: image.left + fraction.left * image.width, top: image.top + fraction.top * image.height,
      right: image.left + fraction.right * image.width,
      bottom: image.top + fraction.bottom * image.height)
  }

  private func fraction(_ frame: CropFrame, in image: CropFrame) -> CropFrame {
    guard image.width > 0, image.height > 0 else { return crop }
    return CropFrame(
      left: (frame.left - image.left) / image.width, top: (frame.top - image.top) / image.height,
      right: (frame.right - image.left) / image.width,
      bottom: (frame.bottom - image.top) / image.height)
  }

  private func dragGesture(image: CropFrame) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { (value: DragGesture.Value) in
        let current = view(crop, in: image)
        if handle == .none && last == .zero {
          handle = CropGeometry.handle(
            x: Double(value.startLocation.x), y: Double(value.startLocation.y), crop: current)
        }
        let dx = Double(value.translation.width - last.width)
        let dy = Double(value.translation.height - last.height)
        last = value.translation
        guard handle != .none else { return }
        let moved = CropGeometry.drag(current, handle, dx: dx, dy: dy, image: image)
        crop = fraction(moved, in: image)
      }
      .onEnded { (_: DragGesture.Value) in
        handle = .none
        last = .zero
      }
  }

  // MARK: actions

  /// A quarter turn clockwise; the crop goes back to the whole photo.
  private func rotate() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    picture = CropEditor.rotated(picture)
    crop = CropFrame(left: 0, top: 0, right: 1, bottom: 1)
  }

  private func save() {
    guard !saving else { return }
    saving = true
    let source = picture
    let region = crop
    Task {
      let data = await Task.detached(priority: .userInitiated) {
        CropEditor.cropped(source, region)
      }.value
      saving = false
      if let data {
        done(data)
      } else {
        toast = s.r("crop_error")
      }
    }
  }

  // MARK: image work

  /// The photo drawn upright (its EXIF orientation applied) at most `maxEdge` on its long side.
  static func upright(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
    let size = image.size
    let ratio = min(1, maxEdge / max(size.width, size.height, 1))
    let target = CGSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: target, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: target))
    }
  }

  /// The photo turned 90 degrees clockwise.
  static func rotated(_ image: UIImage) -> UIImage {
    let target = CGSize(width: image.size.height, height: image.size.width)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: target, format: format).image { context in
      let cg = context.cgContext
      cg.translateBy(x: target.width / 2, y: target.height / 2)
      cg.rotate(by: .pi / 2)
      image.draw(
        in: CGRect(
          x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width,
          height: image.size.height))
    }
  }

  /// The region (fractions of the photo) as a new JPEG of at most 1600 on the long side.
  /// Drawing into a new image leaves no file name, location or EXIF behind.
  nonisolated static func cropped(_ image: UIImage, _ region: CropFrame) -> Data? {
    guard let cg = image.cgImage else { return nil }
    let whole = CropFrame(left: 0, top: 0, right: 1, bottom: 1)
    let px = CropGeometry.pixels(region, image: whole, pixelWidth: cg.width, pixelHeight: cg.height)
    guard let part = cg.cropping(to: CGRect(x: px.x, y: px.y, width: px.width, height: px.height))
    else { return nil }
    let ratio = min(1, 1600 / CGFloat(max(part.width, part.height)))
    let target = CGSize(
      width: max(1, CGFloat(part.width) * ratio), height: max(1, CGFloat(part.height) * ratio))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let clean = UIGraphicsImageRenderer(size: target, format: format).image { _ in
      UIImage(cgImage: part).draw(in: CGRect(origin: .zero, size: target))
    }
    return clean.jpegData(compressionQuality: 0.9)
  }
}

/// What CropImageView draws over the photo: the scrim outside the crop (60% black), the
/// thirds (40% white, 1pt), the white 2pt frame and the 3pt `primary` handles.
struct CropOverlay: View {
  let image: CropFrame
  let crop: CropFrame

  var body: some View {
    ZStack(alignment: .topLeading) {
      scrim
      grid.stroke(Color.white.opacity(0.4), lineWidth: 1)
      Path(rect(crop)).stroke(Color.white, lineWidth: 2)
      handles.stroke(tone("primary"), style: StrokeStyle(lineWidth: 3, lineCap: .round))
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func rect(_ f: CropFrame) -> CGRect {
    CGRect(x: f.left, y: f.top, width: max(0, f.width), height: max(0, f.height))
  }

  private var scrim: some View {
    Path { path in
      path.addRect(rect(image))
      path.addRect(rect(crop))
    }
    .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
  }

  private var grid: Path {
    Path { path in
      for i in 1...2 {
        let x = crop.left + crop.width * Double(i) / 3
        let y = crop.top + crop.height * Double(i) / 3
        path.move(to: CGPoint(x: x, y: crop.top))
        path.addLine(to: CGPoint(x: x, y: crop.bottom))
        path.move(to: CGPoint(x: crop.left, y: y))
        path.addLine(to: CGPoint(x: crop.right, y: y))
      }
    }
  }

  private var handles: Path {
    let l = crop.left
    let t = crop.top
    let r = crop.right
    let b = crop.bottom
    let len = min(CropGeometry.handleLength, min(crop.width, crop.height) / 3)
    let cx = crop.centerX
    let cy = crop.centerY
    let segments: [(Double, Double, Double, Double)] = [
      (l, t, l + len, t), (l, t, l, t + len), (r, t, r - len, t), (r, t, r, t + len),
      (l, b, l + len, b), (l, b, l, b - len), (r, b, r - len, b), (r, b, r, b - len),
      (cx - len / 2, t, cx + len / 2, t), (cx - len / 2, b, cx + len / 2, b),
      (l, cy - len / 2, l, cy + len / 2), (r, cy - len / 2, r, cy + len / 2),
    ]
    return Path { path in
      for segment in segments {
        path.move(to: CGPoint(x: segment.0, y: segment.1))
        path.addLine(to: CGPoint(x: segment.2, y: segment.3))
      }
    }
  }
}
