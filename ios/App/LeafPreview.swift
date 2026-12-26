import ARKit
import AVFoundation
import SwiftUI

struct LeafPreview: UIViewRepresentable {
  let camera: LeafCamera
  let display: LeafDisplay?
  let angle: String

  func makeUIView(context: Context) -> LeafSurface { LeafSurface(camera: camera) }
  func updateUIView(_ view: LeafSurface, context: Context) {
    view.display = display
    view.pill.text = angle
  }
  static func dismantleUIView(_ view: LeafSurface, coordinator: ()) { view.close() }
}

/// The camera renders independently. The display link only transforms paths,
/// interpolating changes of detector geometry without damping camera motion.
final class LeafSurface: UIView {
  private let camera: LeafCamera
  private var video: AVCaptureVideoPreviewLayer?
  private var spatial: ARSCNView?
  private var link: CADisplayLink?
  private var viewport = CGRect.zero
  private var zoom: CGFloat = 1
  private var startZoom: CGFloat = 1
  private var shapes = [Int: CAShapeLayer]()
  private var drawn = [Int: CGRect]()
  private var offsets = [Int: CGRect]()
  private var changed: CFTimeInterval = 0
  private var lastTime: Int?
  private let checks = CAShapeLayer()
  private let discs = CAShapeLayer(), taken = CAShapeLayer(), missing = CAShapeLayer()
  private var marks = [Int: LeafMark]()
  let pill = UILabel()
  var display: LeafDisplay?

  init(camera: LeafCamera) {
    self.camera = camera
    super.init(frame: .zero)
    clipsToBounds = true
    if let ar = camera.ar {
      let view = ARSCNView(frame: .zero)
      view.session = ar
      view.automaticallyUpdatesLighting = false
      view.preferredFramesPerSecond = 30
      view.antialiasingMode = .none
      view.isUserInteractionEnabled = false
      addSubview(view)
      spatial = view
    } else if let view = camera.preview {
      view.videoGravity = .resizeAspectFill
      layer.addSublayer(view)
      video = view
      addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
    }
    checks.fillColor = UIColor.clear.cgColor
    checks.strokeColor = UIColor.white.cgColor
    checks.lineWidth = 3
    checks.lineCap = .round
    checks.lineJoin = .round
    checks.shadowOpacity = 0.9
    checks.shadowRadius = 2
    checks.shadowOffset = .zero
    discs.fillColor = UIColor(tone("live_ink")).withAlphaComponent(0.8).cgColor
    layer.addSublayer(discs)
    for arcs in [missing, taken] {
      arcs.fillColor = nil
      arcs.lineWidth = 3.5
      arcs.lineCap = .round
      layer.addSublayer(arcs)
    }
    missing.strokeColor = UIColor.white.withAlphaComponent(0.5).cgColor
    taken.strokeColor = UIColor(tone("live_accent")).cgColor
    layer.addSublayer(checks)
    pill.textColor = .white
    pill.backgroundColor = UIColor(tone("live_ink"))
    pill.textAlignment = .center
    pill.font = .boldSystemFont(ofSize: 13)
    pill.layer.cornerRadius = 12
    pill.clipsToBounds = true
    pill.isHidden = true
    addSubview(pill)
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
    let timer = CADisplayLink(target: self, selector: #selector(refresh))
    timer.add(to: .main, forMode: .common)
    link = timer
  }
  required init?(coder: NSCoder) { fatalError() }

  func close() {
    link?.invalidate()
    link = nil
    display = nil
    spatial?.isPlaying = false
    spatial?.removeFromSuperview()
    spatial = nil
    video?.removeFromSuperlayer()
    video = nil
  }

  @objc private func pinch(_ recognizer: UIPinchGestureRecognizer) {
    if recognizer.state == .began { startZoom = zoom }
    zoom = min(8, max(1, startZoom * recognizer.scale))
    camera.zoom(zoom)
  }

  @objc private func tap(_ gesture: UITapGestureRecognizer) {
    let point = gesture.location(in: self)
    guard viewport.contains(point) else { return }
    let id = drawn.filter { $0.value.contains(point) }.min {
      $0.value.width * $0.value.height < $1.value.width * $1.value.height
    }?.key
    let local = CGPoint(x: point.x - viewport.minX, y: point.y - viewport.minY)
    let focus = video?.captureDevicePointConverted(fromLayerPoint: local) ?? .zero
    camera.tap(id, point: focus)
  }

  private func rect(_ box: LiveBox) -> CGRect {
    CGRect(x: viewport.minX + CGFloat(box.left) * viewport.width,
           y: viewport.minY + CGFloat(box.top) * viewport.height,
           width: CGFloat(box.width) * viewport.width, height: CGFloat(box.height) * viewport.height)
  }

  @objc private func refresh() {
    let now = CACurrentMediaTime()
    let scene = camera.scene
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    // Fit the whole detector input. Never count leaves outside the preview.
    let width = min(bounds.width, bounds.height * scene.aspect)
    let height = width / scene.aspect
    let area = CGRect(x: bounds.midX - width/2, y: bounds.midY - height/2, width: width, height: height)
    if area != viewport {
      viewport = area
      spatial?.frame = area
      video?.frame = area
    }
    guard let display = camera.display ?? display else { return }
    let fresh = lastTime != display.time
    if fresh {
      lastTime = display.time
      changed = now
      offsets.removeAll(keepingCapacity: true)
    }
    let factor = UIAccessibility.isReduceMotionEnabled ? 0 : CGFloat(max(0, 1 - (now - changed) / 0.08))
    let source = display.scene
    let shift = scene.generation == source.generation ? scene.transform.since(source.transform) : LeafShift()
    let path = CGMutablePath()
    let dots = CGMutablePath(), filled = CGMutablePath(), empty = CGMutablePath()
    pill.isHidden = true
    let advice = display.snapshot.advice
    func check(_ p: CGPoint, scale: CGFloat = 1) {
      guard viewport.contains(p) else { return }
      path.move(to: CGPoint(x: p.x-7*scale, y: p.y))
      path.addLine(to: CGPoint(x: p.x-2*scale, y: p.y+5*scale))
      path.addLine(to: CGPoint(x: p.x+8*scale, y: p.y-6*scale))
    }
    var seen = Set<Int>()
    for leaf in display.snapshot.leaves {
      let t = leaf.track, id = t.id
      let age = Int(LiveTiming.now) - t.seen
      guard age <= 600 else { continue }
      var box = shift.apply(t.box)
      if let point = t.world, let pose = scene.pose, let from = source.pose, let projected = pose.project(point) {
        let scale = leafDistance(from.origin, point) / max(0.05, leafDistance(pose.origin, point))
        let dx = projected.x - 0.5 - (t.box.x - 0.5) * scale
        let dy = projected.y - 0.5 - (t.box.y - 0.5) * scale
        box = LeafShift(dx: dx, dy: dy, scale: scale).apply(t.box)
      }
      var r = rect(box)
      guard viewport.intersects(r) else { continue }
      if fresh, let old = drawn[id] {
        offsets[id] = CGRect(x: old.minX-r.minX, y: old.minY-r.minY,
                             width: old.width-r.width, height: old.height-r.height)
      }
      if let delta = offsets[id] {
        r.origin.x += factor * delta.origin.x
        r.origin.y += factor * delta.origin.y
        r.size.width += factor * delta.size.width
        r.size.height += factor * delta.size.height
      }
      seen.insert(id)
      drawn[id] = r
      let outline = shapes[id] ?? CAShapeLayer()
      if shapes[id] == nil {
        shapes[id] = outline
        layer.insertSublayer(outline, below: discs)
        outline.fillColor = UIColor.clear.cgColor
      }
      outline.strokeColor = (leaf.locked ? UIColor.systemBlue : UIColor.white).cgColor
      outline.lineWidth = leaf.locked ? 3 : (display.snapshot.advice.id == id ? 2 : 1)
      outline.opacity = min(1, Float(600 - age) / 120)
      if leaf.collected && !leaf.partial && !leaf.locked { outline.opacity *= 0.47 }
      outline.path = CGPath(roundedRect: r.intersection(viewport), cornerWidth: 8, cornerHeight: 8, transform: nil)
      let pop = marks[id, default: LeafMark()].scale(leaf.sides, at: now)
      let scale: CGFloat = UIAccessibility.isReduceMotionEnabled ? 1 : CGFloat(pop)
      let p = CGPoint(x: r.midX, y: r.midY)
      if leaf.partial && viewport.contains(p) {
        let radius = min(13, r.width / 3, r.height / 3) * scale
        dots.addEllipse(in: CGRect(x: p.x-radius, y: p.y-radius, width: radius*2, height: radius*2))
        let step = 360 / CGFloat(display.snapshot.sides)
        for side in 0..<display.snapshot.sides {
          let arc = side < leaf.sides ? filled : empty
          let start = CGFloat(side) * step - 90 + 23
          let a = start * .pi / 180
          let b = (start + step - 46) * .pi / 180
          let reach = radius * 0.6
          arc.move(to: CGPoint(x: p.x + reach * cos(a), y: p.y + reach * sin(a)))
          arc.addArc(center: p, radius: reach, startAngle: a, endAngle: b, clockwise: false)
        }
      } else if leaf.collected && !leaf.partial && (t.world == nil || scene.pose == nil) {
        check(p, scale: scale)
      }
      if advice.id == id && (advice.hint == .moveAside || advice.hint == .angle) && (!leaf.collected || leaf.partial) {
        let w = min(viewport.width, pill.intrinsicContentSize.width + 20)
        let x = min(viewport.maxX-w, max(viewport.minX, r.midX-w/2))
        let y = min(viewport.maxY-26, max(viewport.minY, r.minY-30))
        pill.frame = CGRect(x: x, y: y, width: w, height: 26)
        pill.isHidden = false
      }
    }
    if let pose = scene.pose {
      for mark in display.marks {
        if let p = pose.project(mark) {
          check(CGPoint(x: viewport.minX + viewport.width * CGFloat(p.x),
                        y: viewport.minY + viewport.height * CGFloat(p.y)))
        }
      }
    }
    discs.path = dots
    missing.path = empty
    taken.path = filled
    checks.path = path
    for id in shapes.keys where !seen.contains(id) {
      shapes.removeValue(forKey: id)?.removeFromSuperlayer()
      drawn[id] = nil
      marks[id] = nil
    }
  }
}
