import ARKit
import AVFoundation
import ImageIO
import SwiftUI

extension Session {
  var leafDemo: Bool {
    #if DEBUG
    return demo && ProcessInfo.processInfo.arguments.contains("-LiveAdmin")
    #else
    return false
    #endif
  }

  func leafAdmin() async -> Bool {
    if demo { return leafDemo }
    guard let actor = member?.actorID, ScannerConnectivity.shared.online,
      let staff: ModerationStaff = try? await API.fetch(API.request("community/admin/me"))
    else { return false }
    return staff.available == true && staff.isAdmin && actor == member?.actorID && !Task.isCancelled
  }
}

/// Asks whether the member is an admin, who alone scans while the server keeps the live scan
/// closed. Nothing is asked once it is open.
private struct LeafStaff: ViewModifier {
  @EnvironmentObject private var s: Store
  @EnvironmentObject private var session: Session
  @ObservedObject private var network = ScannerConnectivity.shared
  @Environment(\.scenePhase) private var phase
  @Binding var admin: Bool
  let shown: Bool

  private var member: String? {
    guard shown, !s.liveOpen, phase == .active, session.leafDemo || (network.online && session.signedIn)
    else { return nil }
    return session.member?.actorID ?? "demo"
  }

  func body(content: Content) -> some View {
    content.task(id: member) {
      admin = false
      guard member != nil else { return }
      let allowed = await session.leafAdmin()
      if !Task.isCancelled { admin = allowed }
    }
  }
}

extension View {
  func leafStaff(_ admin: Binding<Bool>, shown: Bool) -> some View {
    modifier(LeafStaff(admin: admin, shown: shown))
  }
}

extension Store {
  func leafHint(_ hint: LeafHint) -> String {
    switch hint {
    case .find: return r("live_scan_find_leaves")
    case .closer: return r("live_scan_closer")
    case .zoom: return r("live_scan_zoom")
    case .steady: return r("live_scan_still")
    case .hold: return r("live_scan_hold_leaf")
    case .still: return r("live_scan_hold_photo")
    case .moveAside: return r("live_scan_side")
    case .goBack: return r("live_scan_go_back")
    case .angle: return r("live_scan_angle")
    case .fit: return r("live_scan_fit_leaf")
    case .dark: return r("live_scan_dark")
    case .glare: return r("live_scan_bright")
    case .keep: return r("live_scan_keep_going")
    case .more: return r("live_scan_show_more")
    case .move: return r("live_scan_around")
    case .done: return r("live_scan_checking_label")
    case .left: return r("live_scan_around_left")
    case .right: return r("live_scan_around_right")
    case .tracking: return r("live_scan_ar_tracking")
    case .range: return r("live_scan_ar_range")
    case .aim: return t("Keep the plant in view", "Держите растение в кадре")
    }
  }
}

struct LeafLiveScreen: View {
  /// The plant whose page started the scan: the result joins it.
  var plantID: UUID? = nil
  @EnvironmentObject private var s: Store
  @EnvironmentObject private var session: Session
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @ObservedObject private var network = ScannerConnectivity.shared
  @State private var run = UUID()
  @State private var camera: LeafCamera?
  @State private var display: LeafDisplay?
  @State private var ownerID: String?
  @State private var spatial = false
  @State private var light = false
  @State private var metrics = false
  @State private var metricsAllowed = false
  @State private var confirmedAdmin: String?
  @State private var pending: LeafUpload?
  /// The answers so far, in the order of the leaves.
  @State private var answers = [Diagnosis?]()
  /// Why the pass has no answer, once the automatic attempts are over.
  @State private var trouble: LeafTrouble?
  @State private var attempt = 0
  @State private var checkingLeaves = false
  @State private var longCheck = false
  @State private var failure: (title: String, body: String)?
  @State private var message: String?
  @State private var closing = false
  @State private var result: LeafRecord?
  @State private var saved = false
  @State private var checkingSpecies = false
  @State private var paused = false
  @State private var tooHot = ProcessInfo.processInfo.thermalState == .critical
  @State private var permissionDenied = false

  /// Nobody touches the screen while the camera moves around the plant and the leaves are checked.
  private var working: Bool { result == nil && failure == nil && trouble == nil }

  var body: some View {
    NavigationStack {
      Group {
        if let result {
          LeafResultPage(record: result, again: { restart(false) }, saved: saved, naming: checkingSpecies,
                         close: { dismiss() })
        } else if let failure {
          VStack(spacing: Space.lg) {
            Text(failure.title).appFont(.title).multilineTextAlignment(.center)
            if !failure.body.isEmpty { Text(failure.body).appFont(.body).multilineTextAlignment(.center) }
            if permissionDenied {
              Button(s.r("live_scan_open_settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
              }.appButton(.filled)
            } else {
              Button(s.r("live_scan_again")) { restart(false) }.appButton(.filled)
            }
            Button(s.r("cancel")) { dismiss() }.appButton(.outlined)
          }.padding(Space.gutter).pageBackground()
        } else if let pending {
          checking(pending)
          .task(id: attempt) { await check(pending) }
          .task(id: checkingLeaves) {
            longCheck = false
            guard checkingLeaves else { return }
            try? await Task.sleep(for: .seconds(LeafUpload.longCheckSeconds))
            if !Task.isCancelled { longCheck = true }
          }
          .alert(s.r("live_scan_check_in_progress_title"), isPresented: $closing) {
            Button(s.r("live_scan_keep_checking"), role: .cancel) {
              // A check that has stopped goes on with this. A running one needs nothing.
              if trouble?.resends(signedIn: session.signedIn) == true { attempt += 1 }
            }
            Button(s.r("live_scan_close_anyway"), role: .destructive) { dismiss() }
          } message: { Text(s.r("live_scan_check_in_progress_body")) }
        } else {
          capture
            .task(id: run) { await start(run) }
            .task(id: network.online || session.leafDemo ? run : nil) {
              let allowed = await session.leafAdmin()
              if !Task.isCancelled {
                metricsAllowed = allowed
                if allowed { confirmedAdmin = session.member?.actorID }
              }
            }
        }
      }
      .snackbar($message)
    }
    .signInGate()
    .onChange(of: session.phase) { _, account in
      if !account.holds(ownerID) { stop(); dismiss() }
    }
    .onChange(of: network.online) { _, online in
      if !online { metricsAllowed = false; metrics = false }
      else if trouble?.pause(0) != nil { attempt += 1 }
    }
    .onChange(of: working, initial: true) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
    .onChange(of: phase) { _, value in
      if value == .background && pending == nil && result == nil {
        paused = true
        stop()
      } else if value == .active && (paused || permissionDenied) { restart(spatial) }
    }
    .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
      tooHot = ProcessInfo.processInfo.thermalState == .critical
    }
    .onDisappear {
      stop()
      UIApplication.shared.isIdleTimerDisabled = false
    }
  }

  /// The sent pass: its leaves fill in as their answers arrive, the plant gets no verdict before
  /// the last one. When the check stops, the page says why and what can be done about it.
  private func checking(_ upload: LeafUpload) -> some View {
    let photos = upload.batch.photos
    let rows = zip(photos, answers).map { LeafAnswer($0.0.leading($0.1), $0.1) }
    let done = rows.filter { $0.response != nil }
    let text = checkingText(upload, done: done.count)
    return ScrollView {
      VStack(spacing: Space.lg) {
        if trouble == nil { ProgressView() }
        Text(text.title).appFont(.title).accessibilityIdentifier("liveChecking")
        Text(text.body).appFont(.body)
        if done.isEmpty {
          LeafSlots(photos: photos, goal: photos.count)
        } else {
          VStack(alignment: .leading, spacing: Space.md) {
            ForEach(trouble == nil ? rows : done) { row in
              LeafRowView(row: row, detail: s.leafReason(row) ?? s.r("confidence_format", row.answer?.percent ?? 0),
                          checking: true)
            }
          }.card().multilineTextAlignment(.leading)
        }
      }.padding(Space.gutter).frame(maxWidth: .infinity).foregroundStyle(ink).multilineTextAlignment(.center)
    }
    .pageBackground()
    .bottomBar {
      ActionBar {
        Button(s.r("cancel")) {
          let asks = LeafTrouble.asksBeforeClosing(trouble, signedIn: session.signedIn)
          if asks { closing = true } else { dismiss() }
        }.glassButton()
        if let trouble { next(trouble) }
      }
    }
  }

  /// Send again when that can help, sign in for a guest without scans left, or a new scan.
  @ViewBuilder private func next(_ trouble: LeafTrouble) -> some View {
    switch trouble {
    case .denied(let denial) where !denial.guest: EmptyView()
    case .denied where !session.signedIn:
      Button(s.r("metered_sign_in")) { Task { _ = await session.requireAccount(.general) } }
        .glassButton(prominent: true).accessibilityIdentifier("liveSignIn")
    case .refused:
      Button(s.r("live_scan_again")) { restart(false) }.glassButton(prominent: true)
    default:
      Button(s.r("live_scan_send_again")) { attempt += 1 }
        .glassButton(prominent: true).accessibilityIdentifier("liveSendAgain")
    }
  }

  private func checkingText(_ upload: LeafUpload, done: Int) -> (title: String, body: String) {
    let total = upload.batch.photos.count
    guard let trouble else {
      let title = done > 0 ? s.r("live_scan_progress_leaves", done, total)
        : s.rq("live_scan_checking_photos", total)
      if !network.online { return (title, s.r("live_scan_wait_network")) }
      return (title, longCheck ? s.r("live_scan_checking_long") : s.r("live_scan_checking_time"))
    }
    let names = trouble.text(accepted: upload.accepted)
    var body = s.r(names.body)
    if !network.online && trouble.pause(0) != nil { body = s.r("live_scan_wait_network") }
    if case .denied(let denial) = trouble, denial.guest {
      body = session.signedIn ? s.r("live_scan_signed_in_note") : body + "\n" + s.r("live_scan_sign_in_note")
    }
    return (s.r(names.title), body)
  }

  private var capture: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Button { stop(); dismiss() } label: { Icon("ic_close").frame(width: 44, height: 44) }
          .glassButton().accessibilityLabel(s.r("cancel")).accessibilityIdentifier("liveClose")
        Spacer()
        if let camera, !spatial {
          Button { light.toggle(); camera.torch(light) } label: {
            Icon(light ? "ic_flash_on" : "ic_flash_off").frame(width: 44, height: 44)
          }.glassButton().accessibilityLabel(s.r("flash"))
        }
        if metricsAllowed && (network.online || session.leafDemo) {
          Button {
            if metrics { metrics = false }
            else { Task { metrics = await session.leafAdmin() } }
          } label: { Image(systemName: "speedometer").frame(width: 44, height: 44) }
            .glassButton().accessibilityLabel(s.r("live_scan_metrics")).accessibilityIdentifier("liveMetrics")
        }
        if !s.demo && ARWorldTrackingConfiguration.isSupported && display != nil {
          Button(s.r(spatial ? "live_scan_mode_2d" : "live_scan_mode_ar")) { restart(!spatial) }
            .glassButton().accessibilityLabel(s.r(spatial ? "live_scan_use_2d" : "live_scan_use_ar"))
        }
      }
      ZStack {
        if let camera {
          LeafPreview(camera: camera, display: display, angle: s.r("live_pill_angle")).id(run)
        } else if s.demo, let data = display?.submission.overview, let image = UIImage(data: data) {
          Image(uiImage: image).resizable().scaledToFit()
        } else {
          ProgressView().tint(.white)
        }
        if metrics && metricsAllowed, let m = display?.submission.metrics {
          VStack(alignment: .leading, spacing: Space.xxs) {
            Text(String(format: "%.1f fps   %@   %.1f ms\n%@   %.1f ms   %@ %d",
                      m.fps, m.backend, m.detectorMS / Double(max(1, m.frames + m.tiles)),
                      m.classifier, m.aquaMS / Double(max(1, m.classified)),
                      s.t("Heat", "Нагрев"), m.thermalEnd))
            if let detector = m.detectorPlan { Text(summary("640", detector)) }
            if let aqua = m.aquaPlan { Text(summary("Aqua", aqua)) }
          }
            .appFont(.caption).padding(Space.sm).glass(tint: tone("camera_control_scrim"))
            .frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if spatial {
        HStack {
          LeafRing(directions: display?.snapshot.directions ?? LeafDirections())
          Button(s.r("live_scan_centre")) {
            camera?.centreAgain()
          }.glassButton()
        }
      }
      Text(tooHot
        ? s.t("Your iPhone is too hot. Scanning will resume when it cools down.",
              "iPhone перегрелся. Сканирование продолжится, когда он остынет.")
        : (display.map { s.leafHint($0.snapshot.advice.hint) } ?? s.r("live_scan_preparing")))
        .appFont(.title).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      if let state = display?.snapshot, state.goal > 0 {
        LeafSlots(photos: state.photos, goal: state.goal, sides: state.sides)
      }
      if let display, !display.submission.photos.isEmpty {
        Button(s.rq("live_scan_check", display.submission.photos.count)) { submit(camera?.display?.submission ?? display.submission) }
          .glassButton(prominent: true).accessibilityIdentifier("liveFinish")
      }
      Text(s.r("live_scan_note"))
        .appFont(.caption).multilineTextAlignment(.center)
    }
    .padding(.horizontal, Space.md).padding(.bottom, Space.sm)
    .foregroundStyle(Color.white).background(Color.black.ignoresSafeArea())
    .environment(\.colorScheme, .dark).toolbar(.hidden, for: .navigationBar)
  }

  private func summary(_ name: String, _ plan: LiveBackend) -> String {
    func ms(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "-" }
    let counts = plan.counts.keys.sorted().map { "\($0) \(plan.counts[$0] ?? 0)" }.joined(separator: ", ")
    return "\(name) \(plan.name) \(plan.path.rawValue), \(counts)\n"
      + "Vision \(ms(plan.visionMS)), Core ML \(ms(plan.directMS)), CPU+ANE \(ms(plan.neuralMS)) ms"
  }

  private func stop() {
    camera?.stop()
    camera = nil
    display = nil
    light = false
  }

  private func restart(_ ar: Bool) {
    stop()
    metrics = false
    metricsAllowed = false
    confirmedAdmin = nil
    paused = false
    permissionDenied = false
    failure = nil
    result = nil
    saved = false
    pending = nil
    answers = []
    trouble = nil
    checkingSpecies = false
    spatial = ar
    run = UUID()
  }

  private func failed(_ id: UUID) {
    guard id == run, !paused, pending == nil, result == nil, failure == nil else { return }
    if spatial {
      restart(false)
      message = s.r("live_scan_ar_failed")
    } else {
      stop()
      failure = noFinder
    }
  }

  private var noFinder: (title: String, body: String) {
    (s.r("live_scan_no_finder_title"), s.r("live_scan_no_finder_body"))
  }

  private func start(_ id: UUID) async {
    if !s.liveOpen {
      let admin = await session.leafAdmin()
      guard id == run, !Task.isCancelled, !paused else { return }
      guard admin else { dismiss(); return }
      confirmedAdmin = session.member?.actorID
    }
    ownerID = session.member?.actorID
    #if DEBUG
    if session.leafDemo { display = LeafDemo.display(); return }
    #endif
    guard !s.demo else { return }
    let granted = await AVCaptureDevice.requestAccess(for: .video)
    guard !Task.isCancelled, !paused, id == run else { return }
    guard granted else {
      permissionDenied = true
      failure = (s.r("camera_permission_needed"), "")
      return
    }
    let source = LeafCamera(spatial: spatial) { Task { @MainActor in failed(id) } }
    camera = source
    source.start()
    defer { source.stop() }
    do {
      for _ in 0..<150 {
        if !s.aqua.busy { break }
        try await Task.sleep(for: .milliseconds(100))
      }
      guard !Task.isCancelled, id == run, !paused, camera === source else { return }
      guard !s.aqua.busy, let models = try await LiveModelStore.shared.open() else {
        guard !Task.isCancelled, id == run, camera === source else { return }
        stop()
        if Aqua.installed { failure = noFinder }
        else {
          failure = (s.t("Live scan needs the Aqua model, which downloads by itself when you are online. Try again in a moment or use a photo scan.",
                         "Для живого скана нужна модель Aqua, она скачивается сама, когда есть интернет. Попробуйте чуть позже или сделайте обычный снимок."), "")
        }
        return
      }
      guard !Task.isCancelled, id == run, !paused, camera === source else { return }
      let worker = Task.detached(priority: .userInitiated) {
        try await LeafWorker(camera: source, models: models).run { update in
          guard id == run, pending == nil, !paused, camera === source else { return }
          if update.snapshot.steps > (display?.snapshot.steps ?? 0) {
            UISelectionFeedbackGenerator().selectionChanged()
          }
          display = update
          if update.snapshot.complete { submit(update.submission) }
        }
      }
      try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: {
        worker.cancel()
        source.stop()
      })
    } catch {
      if !Task.isCancelled, id == run, !paused, camera === source {
        if LeafAccess.refused(error, owner: ownerID, account: session.phase) { s.setLiveOpen(false) }
        if case APIError.server(404, _) = error {
          stop()
          failure = noFinder
        } else { failed(id) }
      }
    }
  }

  private func submit(_ batch: LeafSubmission) {
    guard pending == nil else { return }
    guard !batch.photos.isEmpty else {
      stop()
      failure = (s.r("live_scan_no_photos_title"), s.r("live_scan_no_selection"))
      return
    }
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    batch.plant = plantID
    answers = batch.photos.map { _ in nil }
    pending = LeafUpload(batch, owner: ownerID, link: LeafNetwork(session: session))
    stop()
  }

  /// Sends the pass, or sends it again. It stays on the page until its answer is complete.
  private func check(_ upload: LeafUpload) async {
    trouble = nil
    do {
      let record = try await answer(upload)
      guard session.phase.holds(upload.owner) else { return }
      await saveConfirmed(record, owner: upload.owner)
      guard !Task.isCancelled && session.phase.holds(upload.owner) else { return }
      result = record
      checkingSpecies = true
      // The verdict does not wait for the name. This task ends with the page it replaces.
      Task { await name(record.id, upload) }
    } catch let problem as LeafTrouble {
      trouble = problem
      switch problem {
      case .denied(let denial):
        MeteredDenial.record(denial)
        s.showLimit(APIError.quota)
      case .refused(let error) where LeafAccess.refused(error, owner: upload.owner, account: session.phase):
        s.setLiveOpen(false)
      default: break
      }
    } catch {}
  }

  private func answer(_ upload: LeafUpload) async throws -> LeafRecord {
    #if DEBUG
    if session.leafDemo { return try LeafDemo.record(upload.batch) }
    #endif
    guard !s.demo else { throw LeafTrouble.refused(APIError.unavailable) }
    return try await upload.confirm(checking: { checkingLeaves = $0 }) { answers = upload.answers }
  }

  /// Adds the plant's name to the saved scan, and to the page unless a new scan has begun.
  private func name(_ id: UUID, _ upload: LeafUpload) async {
    let found = await lookUp(upload)
    if pending === upload { checkingSpecies = false }
    guard let (species, common) = found else { return }
    if pending === upload {
      result?.species = species
      result?.common = common
    }
    do { try await s.leafArchive.replaceSpecies(id, species: species, common: common) } catch {
      if pending === upload && saved { message = s.r("live_scan_save_error") }
    }
  }

  private func lookUp(_ upload: LeafUpload) async -> (String, String?)? {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("-SlowPlantName") { try? await Task.sleep(for: .seconds(5)) }
    #endif
    guard !s.demo else { return nil }
    guard let reply = try? await upload.identify(locale: s.locale), case .matches(let matches) = reply.outcome,
      let best = matches.first, let name = best.scientific_name else { return nil }
    return (name, best.common_names?.first)
  }

  private func saveConfirmed(_ record: LeafRecord, owner: String?) async {
    let archive = s.leafArchive
    do {
      // Finishing the local write no longer depends on the lifetime of the screen.
      try await Task.detached {
        let thumbnails = LeafThumbnail.strip(record.photos)
        try await archive.save(record, thumbnails: thumbnails)
      }.value
      if !s.demo, let owner {
        session.sendLeafReports(archive, saved: record.id, owner: owner, confirmed: owner == confirmedAdmin)
      }
      saved = true
      s.newResult = true
      s.liveChanges += 1
    } catch { message = s.r("live_scan_save_error") }
  }
}

private struct LeafRing: View {
  let directions: LeafDirections
  var body: some View {
    ZStack {
      ForEach(0..<12, id: \.self) { i in
        Capsule().fill(directions.covered.contains(i) ? leaf : Color.white)
          .frame(width: i == directions.current ? 6 : 3, height: i == directions.target ? 11 : 6)
          .offset(y: -17).rotationEffect(.degrees(Double(i * 30)))
      }
    }.frame(width: 48, height: 48)
  }
}

enum LeafThumbnail {
  static func image(_ data: Data, size: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceShouldCacheImmediately: true,
                                    kCGImageSourceThumbnailMaxPixelSize: size]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return UIImage(cgImage: cg)
  }
  static func strip(_ photos: [LeafPhoto]) -> [Data] {
    photos.prefix(3).compactMap { image($0.jpeg, size: 240)?.jpegData(compressionQuality: 0.8) }
  }
}

struct LeafSlots: View {
  let photos: [LeafPhoto]
  let goal: Int
  var sides = 1
  var body: some View {
    HStack(spacing: Space.xs) {
      ForEach(0..<goal, id: \.self) { index in
        ZStack {
          Circle().strokeBorder(lineWidth: 1.5)
          if index < photos.count {
            LeafSlot(photo: photos[index]).id(photos[index].id)
            if photos[index].count < sides {
              bars(photos[index].count)
            } else {
              Circle().strokeBorder(tone("live_accent"), lineWidth: 2)
            }
          }
        }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 44)
      }
    }.frame(height: 44)
  }

  private func bars(_ taken: Int) -> some View {
    GeometryReader { proxy in
      let side = proxy.size.width
      HStack(spacing: side * 0.06) {
        ForEach(0..<sides, id: \.self) { i in
          Capsule().fill(i < taken ? tone("live_accent") : Color.white.opacity(0.5))
            .frame(height: side * 0.08)
            .background(Capsule().fill(tone("live_ink")).padding(-side * 0.035))
        }
      }.frame(width: side * 0.6).position(x: side * 0.5, y: side * 0.78)
    }
  }
}

private struct LeafSlot: View {
  let photo: LeafPhoto
  @State private var thumbnail: UIImage?
  var body: some View {
    Group {
      if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill().clipShape(Circle()) }
      else { Color.clear }
    }
    .task(id: photo.time) {
      let data = photo.jpeg
      thumbnail = await Task.detached { LeafThumbnail.image(data, size: 100) }.value
    }
  }
}
