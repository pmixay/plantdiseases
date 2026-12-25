import ARKit
import AVFoundation
import CoreMedia
import CoreMotion
import UIKit
import simd

/// A value copy of camera geometry. No ARFrame, ARCamera or depth map reaches the display link.
struct LeafCameraPose {
  let world, inverse: simd_float4x4
  let intrinsics: simd_float3x3
  let w, h: Float
  var origin: LeafPoint { xyz(world.columns.3) }
  private func xyz(_ v: SIMD4<Float>) -> LeafPoint { LeafPoint(v.x, v.y, v.z) }

  init(_ camera: ARCamera) {
    world = camera.transform
    inverse = simd_inverse(camera.transform)
    intrinsics = camera.intrinsics
    w = Float(camera.imageResolution.width)
    h = Float(camera.imageResolution.height)
  }

  func project(_ point: LeafPoint) -> SIMD2<Float>? {
    let v = inverse * SIMD4<Float>(point, 1)
    guard v.z < -0.02 else { return nil }
    let p = intrinsics * SIMD3<Float>(-v.x / v.z, v.y / v.z, 1)
    return SIMD2<Float>(1 - p.y / h, p.x / w)
  }

  private func ray(_ x: Float, _ y: Float) -> LeafPoint {
    let vector = simd_inverse(intrinsics) * SIMD3<Float>(y * w, (1 - x) * h, 1)
    return xyz(world * SIMD4<Float>(vector.x, -vector.y, -1, 0))
  }

  func point(_ spot: LeafPoint) -> LeafPoint { origin + ray(spot.x, spot.y) * spot.z }

  func spot(_ box: LiveBox, at position: LeafPoint?) -> LeafSpot {
    let length = max(box.width * h / intrinsics.columns.1.y, box.height * w / intrinsics.columns.0.x)
    let depth = position.map { -(inverse * SIMD4<Float>($0, 1)).z }
    return LeafSpot(x: box.x, y: box.y, measured: depth, guess: min(1, max(0.25, 0.1 / length)))
  }

  func locate(_ box: LiveBox, depth: CVPixelBuffer?, session: ARSession, raycast: Bool) -> LeafPoint? {
    let x = box.y, y = 1 - box.x
    let direction = ray(box.x, box.y)
    if let depth, let metres = medianDepth(depth, x, y) { return origin + direction * metres }
    guard raycast else { return nil }
    let query = ARRaycastQuery(origin: origin, direction: simd_normalize(direction),
                               allowing: .estimatedPlane, alignment: .any)
    guard let hit = session.raycast(query).first else { return nil }
    let point = xyz(hit.worldTransform.columns.3)
    return (0.15...3).contains(leafDistance(point, origin)) ? point : nil
  }

  private func medianDepth(_ image: CVPixelBuffer, _ x: Float, _ y: Float) -> Float? {
    guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_DepthFloat32,
      CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(image) else { return nil }
    let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
    let cx = Int(x * Float(w)), cy = Int(y * Float(h))
    guard cx > 0, cy > 0, cx < w - 1, cy < h - 1 else { return nil }
    return withUnsafeTemporaryAllocation(of: Float.self, capacity: 9) { samples -> Float? in
      var count = 0
      for row in (cy-1)...(cy+1) {
        let p = base.advanced(by: row * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: Float.self)
        for i in (cx-1)...(cx+1) where (0.15...3).contains(p[i]) {
          samples[count] = p[i]
          count += 1
        }
      }
      return LeafDepth.consensus(UnsafeMutableBufferPointer(rebasing: samples[..<count]))
    }
  }
}

struct LeafScene {
  var transform = LeafShift()
  var generation = 0
  var pose: LeafCameraPose?
  var exposure: Float = 0.5
  var aspect: CGFloat = 0.75
  /// 2D: this image can place leaves (`LeafBand.upright`).
  var upright = false
  var phone: LeafAttitude?
}

/// Capture and all device configuration live on one serial queue. The delegate queue
/// measures motion independently of both preview rendering and the model worker.
final class LeafCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                        AVCapturePhotoCaptureDelegate, ARSessionDelegate, @unchecked Sendable {
  let capture = AVCaptureSession()
  private(set) var preview: AVCaptureVideoPreviewLayer?
  let ar: ARSession?
  // Buffer only wakeups. AsyncStream.finish() would retain a queued camera
  // packet until drained, even when the worker had already returned.
  let stream: AsyncStream<Void>
  private var waiting: LeafPacket?
  func nextPacket() -> LeafPacket? {
    lock.withLock {
      defer { waiting = nil }
      return waiting
    }
  }
  private let output: AsyncStream<Void>.Continuation
  private let control = DispatchQueue(label: "plant.live.camera", qos: .userInitiated)
  private let frames = DispatchQueue(label: "plant.live.motion", qos: .userInitiated)
  private let photos = AVCapturePhotoOutput()
  private let motion = LeafLuma()
  /// 2D only: AR measures heights itself. Used on `frames`.
  private let attitude: CMMotionManager?
  private let readings = OperationQueue()
  private var aim = LeafAim()
  private var zoomRatio: Float = 1
  private let lock = NSLock()
  private var device: AVCaptureDevice?
  private var baseZoom: CGFloat = 1
  private var latest = LeafScene()
  private var tapped: Int??
  private var resetCentre = false
  private var presentation: LeafDisplay?
  func centreAgain() { lock.withLock { resetCentre = true } }
  func takeReset() -> Bool { lock.withLock { defer { resetCentre = false }; return resetCentre } }
  func publish(_ value: LeafDisplay) { lock.withLock { if !stopping { presentation = value } } }
  var display: LeafDisplay? { lock.withLock { presentation } }
  private var last = -1000
  private var lastFocus = -8000
  private var lastGoodTracking = 0
  private var received = 0
  private var stopping = false
  private var stopped = false
  private var stillReady = false, taking = false
  private var retryAt = 0
  private var spacing = 66
  private var preparer: LeafPreparer?
  private let failed: () -> Void
  private let format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

  @MainActor init(spatial: Bool, failed: @escaping () -> Void) {
    ar = spatial ? ARSession() : nil
    attitude = spatial ? nil : CMMotionManager()
    self.failed = failed
    let pair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    stream = pair.stream
    output = pair.continuation
    super.init()
    // Bind before the control queue begins configuring or starting the session.
    if !spatial { preview = AVCaptureVideoPreviewLayer(session: capture) }
  }

  var scene: LeafScene { lock.withLock { latest } }
  func tap(_ id: Int?, point: CGPoint) {
    lock.withLock { tapped = .some(id) }
    control.async {
      self.lastFocus = Int(LiveTiming.now)
      self.meter(point)
    }
  }

  func follow(_ snapshot: LeafSnapshot) {
    guard ar == nil else { return }
    let fresh = snapshot.leaves.filter { $0.track.box.whole() }
    guard let subject = fresh.first(where: \.locked) ?? fresh.max(by: { $0.size < $1.size }) else { return }
    let point = CGPoint(x: CGFloat(subject.track.box.y), y: 1 - CGFloat(subject.track.box.x))
    control.async {
      let now = Int(LiveTiming.now)
      guard now - self.lastFocus >= 8000 else { return }
      self.lastFocus = now
      self.meter(point)
    }
  }

  private func meter(_ point: CGPoint) {
    adjust { d in
      if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = point }
      if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = point }
      continuous(d)
    }
  }
  func takeTap() -> Int?? { lock.withLock { defer { tapped = nil }; return tapped } }
  func zoom(_ factor: CGFloat) {
    control.async { self.adjust { d in
      let z = max(d.minAvailableVideoZoomFactor, self.baseZoom * factor)
      d.videoZoomFactor = min(d.maxAvailableVideoZoomFactor, z)
      let ratio = Float(d.videoZoomFactor / self.baseZoom)
      self.lock.withLock { self.zoomRatio = ratio }
    } }
  }
  func torch(_ enabled: Bool) {
    control.async { self.adjust { d in
      let mode: AVCaptureDevice.TorchMode = enabled ? .on : .off
      if d.hasTorch && d.isTorchModeSupported(mode) { d.torchMode = mode }
    } }
  }
  private func adjust(_ body: (AVCaptureDevice) -> Void) {
    guard let device, (try? device.lockForConfiguration()) != nil else { return }
    defer { device.unlockForConfiguration() }
    body(device)
  }
  private func continuous(_ d: AVCaptureDevice) {
    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
    if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
  }

  func pace(_ backend: LiveBackend) {
    let ms = LiveTiming.minimumSpacingMS(backend)
    frames.async { self.spacing = ms }
  }

  func enableDetection(_ preparer: LeafPreparer) {
    frames.async { if !self.stopped { self.preparer = preparer } }
  }

  func start() {
    frames.async {
      self.watch()
      self.readings.maxConcurrentOperationCount = 1
      self.attitude?.deviceMotionUpdateInterval = 1.0 / 60
      self.attitude?.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: self.readings) { [weak self] motion, _ in
        guard let self, let motion else { return }
        let q = motion.attitude.quaternion, g = motion.gravity
        self.lock.withLock {
          let view = LeafAttitude(w: Float(q.w), x: Float(q.x), y: Float(q.y), z: Float(q.z),
                                  gravity: LeafPoint(Float(g.x), Float(g.y), Float(g.z)), zoom: self.zoomRatio)
          self.aim.add(view, at: Int(motion.timestamp * 1000))
        }
      }
    }
    control.async {
      if let ar = self.ar {
        guard ARWorldTrackingConfiguration.isSupported else { self.failed(); return }
        let config = ARWorldTrackingConfiguration()
        config.isAutoFocusEnabled = true
        config.isLightEstimationEnabled = false
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
          config.frameSemantics.insert(.sceneDepth)
        }
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats.filter {
          $0.framesPerSecond == 30 && $0.imageResolution.width <= 1920
        }
        if let best = formats.max(by: { $0.imageResolution.width < $1.imageResolution.width }) {
          config.videoFormat = best
        }
        ar.delegateQueue = self.frames
        ar.delegate = self
        ar.run(config, options: [.resetTracking, .removeExistingAnchors])
      } else {
        guard self.configure() else { self.failed(); return }
        self.capture.startRunning()
        if !self.capture.isRunning { self.failed() }
      }
    }
  }

  private func phone(at timestamp: CMTime) -> LeafAttitude? {
    guard timestamp.isNumeric, let clock = capture.synchronizationClock else { return nil }
    let time = CMSyncConvertTime(timestamp, from: clock, to: CMClockGetHostTimeClock()).seconds
    guard time.isFinite else { return nil }
    return lock.withLock { aim.at(Int(time * 1000)) }
  }

  private func watch() {
    let delay = received == 0 ? 10000 : 4000
    frames.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
      guard let self, !self.stopped else { return }
      if Int(LiveTiming.now) - self.received >= delay { self.failed() }
      else { self.watch() }
    }
  }

  func stop() {
    let first = lock.withLock {
      if stopping { return false }
      stopping = true
      waiting = nil
      presentation = nil
      return true
    }
    guard first else { return }
    frames.async {
      self.stopped = true
      self.preparer = nil
      self.attitude?.stopDeviceMotionUpdates()
    }
    output.finish()
    torch(false)
    control.async {
      self.ar?.pause()
      self.ar?.delegate = nil
      if self.capture.isRunning { self.capture.stopRunning() }
    }
  }

  private func configure() -> Bool {
    // A virtual dual-wide/triple starts at the wide field of view and switches
    // to the ultra-wide constituent for close focus on macro-capable phones.
    let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
    guard let camera = types.compactMap({ AVCaptureDevice.default($0, for: .video, position: .back) }).first,
      let input = try? AVCaptureDeviceInput(device: camera) else { return false }
    device = camera
    capture.beginConfiguration()
    defer { capture.commitConfiguration() }
    guard capture.canAddInput(input) else { return false }
    capture.addInput(input)
    if capture.canSetSessionPreset(.photo) { capture.sessionPreset = .photo }
    let video = AVCaptureVideoDataOutput()
    video.alwaysDiscardsLateVideoFrames = true
    guard capture.canAddOutput(video) else { return false }
    capture.addOutput(video)
    guard video.availableVideoPixelFormatTypes.contains(format) else { return false }
    video.automaticallyConfiguresOutputBufferDimensions = false
    video.deliversPreviewSizedOutputBuffers = true
    // Only request AVFoundation's native format here. LivePixels checks
    // IOSurface backing and creates the Metal views without a CPU fallback.
    video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
    video.setSampleBufferDelegate(self, queue: frames)
    func configureConnection(_ connection: AVCaptureConnection?, angle: CGFloat) {
      guard let connection else { return }
      if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
      if connection.isVideoStabilizationSupported && camera.activeFormat.isVideoStabilizationModeSupported(.previewOptimized) {
        connection.preferredVideoStabilizationMode = .previewOptimized
      }
    }
    configureConnection(video.connection(with: .video), angle: 0)
    configureConnection(preview?.connection, angle: 90)
    if capture.canAddOutput(photos) {
      capture.addOutput(photos)
      let sizes = camera.activeFormat.supportedMaxPhotoDimensions.filter { max($0.width, $0.height) <= 4096 }
      if let size = sizes.max(by: { $0.width * $0.height < $1.width * $1.height }),
        photos.availablePhotoPixelFormatTypes.contains(format) {
        if let connection = photos.connection(with: .video), connection.isVideoRotationAngleSupported(0) {
          connection.videoRotationAngle = 0
        }
        photos.maxPhotoDimensions = size
        frames.async { self.stillReady = true }
      } else { capture.removeOutput(photos) }
    }
    adjust { d in
      continuous(d)
      baseZoom = CGFloat(d.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1)
      d.videoZoomFactor = min(d.maxAvailableVideoZoomFactor, max(d.minAvailableVideoZoomFactor, baseZoom))
    }
    return true
  }

  func requestStill() {
    frames.async {
      let now = Int(LiveTiming.now)
      guard self.stillReady, !self.taking, self.motion.steady, now >= self.retryAt else { return }
      self.taking = true
      self.retryAt = now + 2000
      self.control.async {
        guard self.capture.isRunning else { return }
        let settings = AVCapturePhotoSettings(format: [kCVPixelBufferPixelFormatTypeKey as String: self.format])
        settings.maxPhotoDimensions = self.photos.maxPhotoDimensions
        self.photos.capturePhoto(with: settings, delegate: self)
      }
    }
  }

  func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
    let image = photo.pixelBuffer, timestamp = photo.timestamp
    frames.async {
      guard error == nil, let image, CVPixelBufferGetPixelFormatType(image) == self.format else {
        self.stillReady = false
        self.taking = false
        return
      }
      self.offer(image, still: true, phone: self.phone(at: timestamp))
    }
  }
  func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                   error: Error?) {
    if error != nil { frames.async { self.stillReady = false; self.taking = false } }
  }
  func consumedStill(failed: Bool) {
    frames.async {
      if failed { self.stillReady = false }
      self.taking = false
    }
  }

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                     from connection: AVCaptureConnection) {
    if let image = CMSampleBufferGetImageBuffer(sampleBuffer) {
      offer(image, phone: phone(at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
  }

  func session(_ session: ARSession, didUpdate frame: ARFrame) {
    let now = Int(LiveTiming.now)
    guard case .normal = frame.camera.trackingState else {
      if lastGoodTracking == 0 { lastGoodTracking = now }
      if now - lastGoodTracking > 10000 { failed(); lastGoodTracking = now }
      offer(frame.capturedImage)
      return
    }
    lastGoodTracking = now
    offer(frame.capturedImage, pose: LeafCameraPose(frame.camera), depth: frame.sceneDepth?.depthMap)
  }
  func session(_ session: ARSession, didFailWithError error: Error) { failed() }
  func sessionWasInterrupted(_ session: ARSession) { failed() }

  private func offer(_ image: CVPixelBuffer, still: Bool = false, pose: LeafCameraPose? = nil,
                     depth: CVPixelBuffer? = nil, phone: LeafAttitude? = nil) {
    let now = Int(LiveTiming.now)
    guard !stopped else { return }
    received = now
    if !still { motion.track(image, now: now) }
    var view = LeafScene(transform: motion.transform, generation: motion.generation, pose: pose)
    view.exposure = motion.exposure
    view.phone = phone
    view.upright = phone.map { LeafBand.upright($0.gravity) } ?? false
    view.aspect = CGFloat(CVPixelBufferGetHeight(image)) / CGFloat(CVPixelBufferGetWidth(image))
    if !still { lock.withLock { latest = view } }
    guard let preparer else { return }
    guard still || (!taking && now - last >= spacing - 2) else { return }
    guard ProcessInfo.processInfo.thermalState != .critical else { taking = false; return }
    last = max(last + 1, now)
    let frame = LiveFrame(buffer: image, rotation: .clockwise)
    let packet = LeafPacket(frame: frame, time: last, scene: view, depth: depth, still: still,
                            canTakeStill: stillReady, prepared: preparer.prepare(frame))
    lock.withLock { if !stopping { waiting = packet } }
    output.yield(())
  }
}
