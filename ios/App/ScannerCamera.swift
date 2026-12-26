@preconcurrency import AVFoundation
import Network
import SwiftUI
import UIKit

/// The back camera for the scanner, species identification and the light meter: the live
/// picture, still photos, the torch, pinch zoom, tap to focus and the exposure the light
/// meter reads (CameraFragment's CameraX use cases). The session runs only while a screen
/// shows it, as on Android, where the camera is bound exactly while the page is resumed.
@MainActor
final class ScannerCamera: NSObject, ObservableObject {
  enum Access { case unknown, granted, denied }

  @Published private(set) var access: Access = .unknown
  @Published private(set) var hasTorch = false
  @Published private(set) var torchOn = false
  @Published private(set) var zoom: CGFloat = 1
  /// The camera could not be opened (`camera_error`).
  @Published private(set) var failed = false

  let session = AVCaptureSession()
  private let photos = AVCapturePhotoOutput()
  private(set) var device: AVCaptureDevice?
  private var configured = false
  private var takesPhotos = true
  private var pending: ((Data?) -> Void)?
  private let queue = DispatchQueue(label: "com.plantdiseases.scanner.camera")

  /// Reads the permission without asking.
  func refreshAccess() {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: access = .granted
    case .notDetermined: access = .unknown
    default: access = .denied
    }
  }

  /// Asks for the camera when it was never asked; once refused, iOS does not ask again, so
  /// the "Allow Camera" button opens the app's page in Settings instead.
  func requestAccess() async {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .notDetermined:
      let granted = await AVCaptureDevice.requestAccess(for: .video)
      access = granted ? .granted : .denied
    case .authorized:
      access = .granted
    default:
      access = .denied
      if let url = URL(string: UIApplication.openSettingsURLString) {
        _ = await UIApplication.shared.open(url)
      }
    }
  }

  /// Opens the back camera. `photos` adds the still-photo output the scanner needs; the
  /// light meter only reads the exposure.
  func start(photos wantsPhotos: Bool = true) {
    refreshAccess()
    guard access == .granted else { return }
    if !configured {
      takesPhotos = wantsPhotos
      configure()
    }
    guard configured else { return }
    let session = self.session
    queue.async {
      if !session.isRunning { session.startRunning() }
    }
  }

  /// Closes the camera and turns the torch off.
  func stop() {
    if torchOn { setTorch(false) }
    let session = self.session
    queue.async {
      if session.isRunning { session.stopRunning() }
    }
  }

  private func configure() {
    guard
      let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
      let input = try? AVCaptureDeviceInput(device: camera)
    else {
      failed = true
      return
    }
    session.beginConfiguration()
    session.sessionPreset = takesPhotos ? .photo : .medium
    if session.canAddInput(input) { session.addInput(input) }
    if takesPhotos, session.canAddOutput(photos) { session.addOutput(photos) }
    session.commitConfiguration()
    device = camera
    hasTorch = camera.hasTorch
    zoom = camera.videoZoomFactor
    configured = true
    failed = false
  }

  // MARK: controls

  func setTorch(_ on: Bool) {
    guard let device, device.hasTorch else { return }
    do {
      try device.lockForConfiguration()
      device.torchMode = on ? .on : .off
      device.unlockForConfiguration()
      torchOn = on
    } catch {
      torchOn = false
    }
  }

  /// Pinch zoom between the camera's limits, at most 8x.
  func setZoom(_ factor: CGFloat) {
    guard let device else { return }
    let low = device.minAvailableVideoZoomFactor
    let high = min(device.maxAvailableVideoZoomFactor, 8)
    let value = min(max(factor, low), high)
    do {
      try device.lockForConfiguration()
      device.videoZoomFactor = value
      device.unlockForConfiguration()
      zoom = value
    } catch {}
  }

  /// Focuses on a point of the picture (0...1 in the sensor's coordinates). Silent: no
  /// reticle is drawn, as on Android.
  func focus(at point: CGPoint) {
    guard let device, device.isFocusPointOfInterestSupported else { return }
    do {
      try device.lockForConfiguration()
      device.focusPointOfInterest = point
      if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
      device.unlockForConfiguration()
    } catch {}
  }

  // MARK: photos

  /// Takes a still photo; `done` receives its JPEG, or nil when the capture failed.
  func capture(_ done: @escaping (Data?) -> Void) {
    guard configured, takesPhotos, session.isRunning, pending == nil else {
      done(nil)
      return
    }
    pending = done
    let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
    photos.capturePhoto(with: settings, delegate: self)
  }

  private func finish(_ data: Data?) {
    let done = pending
    pending = nil
    done?(data)
  }

  // MARK: exposure

  /// The light meter's reading from the current automatic exposure, or nil before the
  /// camera runs.
  func exposureLux() -> Double? {
    guard let device, session.isRunning else { return nil }
    let seconds = CMTimeGetSeconds(device.exposureDuration)
    guard seconds.isFinite, seconds > 0 else { return nil }
    return LightMeterMath.lux(
      aperture: Double(device.lensAperture), exposureSeconds: seconds, iso: Double(device.iso),
      offset: Double(device.exposureTargetOffset))
  }
}

extension ScannerCamera: AVCapturePhotoCaptureDelegate {
  nonisolated func photoOutput(
    _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?
  ) {
    let data: Data? = error == nil ? photo.fileDataRepresentation() : nil
    Task { @MainActor in self.finish(data) }
  }
}

/// The live picture of a `ScannerCamera`, filling its frame. With `gestures`, a tap focuses
/// and a pinch zooms; `zoomed` reports each new zoom for the zoom pill.
struct ScannerPreview: UIViewRepresentable {
  let camera: ScannerCamera
  var gestures: Bool = true
  var zoomed: (@MainActor (CGFloat) -> Void)? = nil

  func makeCoordinator() -> ScannerPreviewCoordinator {
    ScannerPreviewCoordinator(camera: camera)
  }

  func makeUIView(context: Context) -> ScannerPreviewSurface {
    let view = ScannerPreviewSurface()
    view.backgroundColor = .black
    view.preview.session = camera.session
    view.preview.videoGravity = .resizeAspectFill
    if gestures {
      let tap = UITapGestureRecognizer(
        target: context.coordinator, action: #selector(ScannerPreviewCoordinator.tapped(_:)))
      let pinch = UIPinchGestureRecognizer(
        target: context.coordinator, action: #selector(ScannerPreviewCoordinator.pinched(_:)))
      view.addGestureRecognizer(tap)
      view.addGestureRecognizer(pinch)
    }
    context.coordinator.surface = view
    return view
  }

  func updateUIView(_ view: ScannerPreviewSurface, context: Context) {
    context.coordinator.zoomed = zoomed
  }
}

/// The view behind `ScannerPreview`: its layer is the camera's preview layer.
final class ScannerPreviewSurface: UIView {
  override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
  var preview: AVCaptureVideoPreviewLayer {
    // The layer class above makes this cast always succeed.
    layer as! AVCaptureVideoPreviewLayer
  }
}

@MainActor
final class ScannerPreviewCoordinator: NSObject {
  let camera: ScannerCamera
  weak var surface: ScannerPreviewSurface?
  var zoomed: (@MainActor (CGFloat) -> Void)?
  private var startZoom: CGFloat = 1

  init(camera: ScannerCamera) {
    self.camera = camera
  }

  @objc func tapped(_ gesture: UITapGestureRecognizer) {
    guard let surface else { return }
    let point = surface.preview.captureDevicePointConverted(
      fromLayerPoint: gesture.location(in: surface))
    camera.focus(at: point)
  }

  @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
    switch gesture.state {
    case .began:
      startZoom = camera.zoom
    case .changed:
      camera.setZoom(startZoom * gesture.scale)
      zoomed?(camera.zoom)
    default:
      break
    }
  }
}

/// Whether the phone has a network path, for the offline strips and the offline rules of the
/// scanner (Android's ConnectivityObserver).
@MainActor
final class ScannerConnectivity: ObservableObject {
  static let shared = ScannerConnectivity()
  @Published private(set) var online = true
  private let monitor = NWPathMonitor()

  private init() {
    monitor.pathUpdateHandler = { [weak self] path in
      let reachable = path.status == .satisfied
      Task { @MainActor in self?.online = reachable }
    }
    monitor.start(queue: DispatchQueue(label: "com.plantdiseases.scanner.network"))
  }
}

/// The rule-of-thirds guide over the camera (GridOverlayView): 1pt lines in
/// `scan_frame_color`.
struct ScannerGrid: View {
  var body: some View {
    GeometryReader { geo in
      Path { path in
        let w = geo.size.width
        let h = geo.size.height
        for i in 1...2 {
          let x = w * CGFloat(i) / 3
          let y = h * CGFloat(i) / 3
          path.move(to: CGPoint(x: x, y: 0))
          path.addLine(to: CGPoint(x: x, y: h))
          path.move(to: CGPoint(x: 0, y: y))
          path.addLine(to: CGPoint(x: w, y: y))
        }
      }
      .stroke(tone("scan_frame_color"), lineWidth: 1)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
