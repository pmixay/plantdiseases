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

extension Store {
  // The Android camera resources ship in strings_live_scan.xml with the v2 lanes.
  // Keep the iPhone usable with the earlier resource bundle during integration.
  func liveText(_ name: String, _ en: String, _ ru: String) -> String {
    AndroidStrings.bundled?.hasString(name) == true ? r(name) : t(en, ru)
  }

  func checkLeaves(_ count: Int) -> String {
    let name = "live_scan_check"
    if AndroidStrings.bundled?.hasPlural(name) == true { return rq(name, count) }
    let ru = count == 1 ? "лист" : count < 5 ? "листа" : "листьев"
    return t(count == 1 ? "Check 1 leaf" : "Check \(count) leaves", "Проверить \(count) \(ru)")
  }

  func checkingLeaves(_ count: Int) -> String {
    let name = "live_scan_checking_photos"
    if AndroidStrings.bundled?.hasPlural(name) == true { return rq(name, count) }
    if count == 1 { return t("Checking one leaf…", "Проверяем один лист…") }
    return t("Checking \(count) leaves…", "Проверяем \(count) \(count < 5 ? "листа" : "листьев")…")
  }

  func leafHint(_ hint: LeafHint) -> String {
    switch hint {
    case .find: return r("live_scan_find_leaves")
    case .closer: return r("live_scan_closer")
    case .zoom: return liveText("live_scan_zoom", "Zoom in with two fingers", "Приблизьте картинку двумя пальцами")
    case .steady: return r("live_scan_still")
    case .hold: return r("live_scan_hold_leaf")
    case .still: return liveText("live_scan_hold_photo", "Hold still for a whole plant photo", "Не двигайтесь, снимаем всё растение")
    case .angle: return liveText("live_scan_angle", "Try a slightly different angle", "Слегка измените угол съёмки")
    case .fit: return r("live_scan_fit_leaf")
    case .dark: return r("live_scan_dark")
    case .glare: return r("live_scan_bright")
    case .keep: return liveText("live_scan_keep_going", "Move slowly along the leaves", "Медленно ведите камеру вдоль листьев")
    case .more: return r("live_scan_show_more")
    case .move: return r("live_scan_around")
    case .done: return r("live_scan_checking_label")
    case .left: return liveText("live_scan_around_left", "Move left around the plant", "Обойдите растение слева")
    case .right: return liveText("live_scan_around_right", "Move right around the plant", "Обойдите растение справа")
    case .tracking: return liveText("live_scan_ar_tracking", "Move slowly from side to side", "Медленно поводите телефоном из стороны в сторону")
    case .range: return liveText("live_scan_ar_range", "View the plant from the side", "Посмотрите на растение сбоку")
    case .aim: return t("Keep the plant in view", "Держите растение в кадре")
    }
  }
}

struct LeafLiveScreen: View {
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
  @State private var pending: LeafSubmission?
  @State private var failure: String?
  @State private var message: String?
  @State private var closing = false
  @State private var result: LeafRecord?
  @State private var saved = false
  @State private var checkingSpecies = false
  @State private var paused = false
  @State private var permissionDenied = false

  var body: some View {
    NavigationStack {
      Group {
        if let result {
          LeafResultPage(record: result, again: { restart(false) }, saved: saved, close: { dismiss() })
        } else if let failure {
          VStack(spacing: Space.lg) {
            Text(failure).appFont(.title).multilineTextAlignment(.center)
            if permissionDenied {
              Button(s.liveText("live_scan_open_settings", "Open Settings", "Открыть настройки")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
              }.appButton(.filled)
            } else {
              Button(s.r("live_scan_again")) { restart(false) }.appButton(.filled)
            }
            Button(s.r("cancel")) { dismiss() }.appButton(.outlined)
          }.padding(Space.gutter).pageBackground()
        } else if let pending {
          VStack(spacing: Space.lg) {
            ProgressView()
            Text(checkingSpecies ? s.r("live_scan_plant_wait") : s.checkingLeaves(pending.photos.count))
              .appFont(.title)
            Text(s.t("Keep the app open until the check finishes.", "Не закрывайте приложение до конца проверки."))
              .appFont(.body).multilineTextAlignment(.center)
            LeafSlots(photos: pending.photos, goal: pending.photos.count)
            Button(s.r("cancel")) { closing = true }.appButton(.outlined)
          }
          .padding(Space.gutter).pageBackground()
          .task(id: pending.id) { await upload(pending) }
          .alert(s.r("live_scan_check_in_progress_title"), isPresented: $closing) {
            Button(s.r("live_scan_keep_checking"), role: .cancel) {}
            Button(s.r("live_scan_close_anyway"), role: .destructive) { dismiss() }
          } message: { Text(s.r("live_scan_check_in_progress_body")) }
        } else {
          capture
            .task(id: run) { await start(run) }
            .task(id: network.online || session.leafDemo ? run : nil) {
              let allowed = await session.leafAdmin()
              if !Task.isCancelled { metricsAllowed = allowed }
            }
        }
      }
      .snackbar($message)
    }
    .signInGate()
    .onChange(of: session.member?.actorID) { _, _ in stop(); dismiss() }
    .onChange(of: network.online) { _, online in
      if !online { metricsAllowed = false; metrics = false }
    }
    .onChange(of: phase) { _, value in
      if value == .background && pending == nil && result == nil {
        paused = true
        stop()
      } else if value == .active && (paused || permissionDenied) { restart(spatial) }
    }
    .onDisappear { stop() }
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
          Button(spatial ? "2D" : "AR") { restart(!spatial) }
            .glassButton().accessibilityLabel(s.r(spatial ? "live_scan_use_2d" : "live_scan_use_ar"))
        }
      }
      ZStack {
        if let camera {
          LeafPreview(camera: camera, display: display).id(run)
        } else if s.demo, let data = display?.submission.overview, let image = UIImage(data: data) {
          Image(uiImage: image).resizable().scaledToFit()
        } else {
          ProgressView().tint(.white)
        }
        if metrics && metricsAllowed, let m = display?.submission.metrics {
          Text(String(format: "%.1f fps   %@   %.1f ms\n%@   %.1f ms   %@ %d",
                      m.fps, m.backend, m.detectorMS / Double(max(1, m.frames + m.tiles)),
                      m.classifier, m.aquaMS / Double(max(1, m.classified)),
                      s.t("Heat", "Нагрев"), m.thermalEnd))
            .appFont(.caption).padding(Space.sm).glass(tint: tone("camera_control_scrim"))
            .frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if spatial {
        HStack {
          LeafRing(directions: display?.snapshot.directions ?? LeafDirections())
          Button(s.liveText("live_scan_centre", "Set centre again", "Задать центр заново")) {
            camera?.centreAgain()
          }.glassButton()
        }
      }
      Text(display.map { s.leafHint($0.snapshot.advice.hint) }
           ?? s.liveText("live_scan_preparing", "Getting ready to find leaves…", "Готовимся искать листья…"))
        .appFont(.title).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      if let state = display?.snapshot, state.goal > 0 {
        LeafSlots(photos: state.photos, goal: state.goal)
      }
      if let display, !display.submission.photos.isEmpty {
        Button(s.checkLeaves(display.submission.photos.count)) { submit(camera?.display?.submission ?? display.submission) }
          .glassButton(prominent: true).accessibilityIdentifier("liveFinish")
      }
      Text(s.liveText("live_scan_note",
        "At the end, the leaf photos go to our server, and one wide photo goes through it to PlantNet to name the plant.",
        "В конце снимки листьев уйдут на наш сервер, а один общий снимок - через него в PlantNet, чтобы узнать название растения."))
        .appFont(.caption).multilineTextAlignment(.center)
    }
    .padding(.horizontal, Space.md).padding(.bottom, Space.sm)
    .foregroundStyle(Color.white).background(Color.black.ignoresSafeArea())
    .environment(\.colorScheme, .dark).toolbar(.hidden, for: .navigationBar)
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
    paused = false
    permissionDenied = false
    failure = nil
    result = nil
    saved = false
    pending = nil
    checkingSpecies = false
    spatial = ar
    run = UUID()
  }

  private func failed(_ id: UUID) {
    guard id == run, !paused, pending == nil, result == nil else { return }
    if spatial {
      restart(false)
      message = s.liveText("live_scan_ar_failed", "AR is unavailable. Continuing in 2D.",
                           "AR недоступен. Продолжаем в 2D.")
    } else {
      stop()
      failure = s.liveText("live_scan_no_finder_body", "Check your connection and try again. A photo scan is still available.",
                           "Проверьте соединение и попробуйте ещё раз. Можно сделать обычный снимок.")
    }
  }

  private func start(_ id: UUID) async {
    let allowed = await session.leafAdmin()
    guard id == run, !Task.isCancelled, !paused else { return }
    guard allowed else { dismiss(); return }
    ownerID = session.member?.actorID
    #if DEBUG
    if session.leafDemo { display = LeafDemo.display(); return }
    #endif
    guard !s.demo else { return }
    let granted = await AVCaptureDevice.requestAccess(for: .video)
    guard !Task.isCancelled, !paused, id == run else { return }
    guard granted else {
      permissionDenied = true
      failure = s.r("camera_permission_needed")
      return
    }
    let source = LeafCamera(spatial: spatial) { Task { @MainActor in failed(id) } }
    camera = source
    source.start()
    defer { source.stop() }
    do {
      while s.aqua.busy { try await Task.sleep(for: .milliseconds(100)) }
      guard !Task.isCancelled, id == run, !paused, camera === source else { return }
      guard let models = try await LiveModelStore.shared.open() else { throw APIError.unavailable }
      guard !Task.isCancelled, id == run, !paused, camera === source else { return }
      let worker = Task.detached(priority: .userInitiated) {
        try await LeafWorker(camera: source, models: models).run { update in
          guard id == run, pending == nil, !paused, camera === source else { return }
          display = update
          if update.snapshot.complete { submit(update.submission) }
        }
      }
      try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: {
        worker.cancel()
        source.stop()
      })
    } catch {
      if !Task.isCancelled { failed(id) }
    }
  }

  private func submit(_ batch: LeafSubmission) {
    guard pending == nil, !batch.photos.isEmpty else { return }
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    pending = batch
    stop()
  }

  private func upload(_ batch: LeafSubmission) async {
    let owner = ownerID
    guard owner == session.member?.actorID else { return }
    do {
      var record: LeafRecord
      #if DEBUG
      if session.leafDemo {
        record = try LeafDemo.record(batch)
      } else {
        record = try await send(batch, owner: owner)
      }
      #else
      record = try await send(batch, owner: owner)
      #endif
      guard !Task.isCancelled, owner == session.member?.actorID else { return }
      if record.rows.contains(where: { $0.answer != nil }) {
        let photos = record.photos
        let thumbnails = await Task.detached { LeafThumbnail.strip(photos) }.value
        try Task.checkCancellation()
        do {
          try await s.leafArchive.save(record, thumbnails: thumbnails)
          saved = true
          s.newResult = true
        } catch { message = s.r("live_scan_save_error") }
      }
      if !Task.isCancelled && owner == session.member?.actorID { result = record }
    } catch {
      guard !Task.isCancelled else { return }
      if s.showLimit(error) {
        failure = s.liveText("live_scan_network_limit_title", "Too many live scans today", "Лимит живых сканов на сегодня исчерпан")
      } else if error is URLError {
        failure = s.t("No answer from the server. If the photos arrived, this scan may count toward your daily limit.",
                      "Нет ответа от сервера. Если снимки дошли, скан может засчитаться в дневной лимит.")
      } else {
        failure = s.liveText("live_scan_check_failed", "The server could not check these photos. This scan may count toward your daily limit.",
                             "Сервер не смог проверить снимки. Скан может засчитаться в дневной лимит.")
      }
    }
  }

  private func send(_ batch: LeafSubmission, owner: String?) async throws -> LeafRecord {
    guard !s.demo, let owner, owner == session.member?.actorID else { throw APIError.signInRequired }
    let submission = batch
    let request = try await Task.detached(priority: .userInitiated) { try submission.confirm() }.value
    try Task.checkCancellation()
    guard owner == session.member?.actorID else { throw APIError.signInRequired }
    let response: LeafBatch = try await API.fetch(request)
    try Task.checkCancellation()
    var record = try submission.merge(response)
    guard owner == session.member?.actorID else { throw APIError.signInRequired }
    if let request = submission.identify(locale: s.locale) {
      checkingSpecies = true
      do {
        let identity: SpeciesIdentification = try await API.fetch(request)
        if case .matches(let matches) = identity.outcome {
          record.species = matches.first?.scientific_name
          record.common = matches.first?.common_names?.first
        }
      } catch { s.showLimit(error) }
    }
    return record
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
  var body: some View {
    HStack(spacing: Space.xs) {
      ForEach(0..<goal, id: \.self) { index in
        ZStack {
          Circle().strokeBorder(lineWidth: 1.5)
          if index < photos.count { LeafSlot(photo: photos[index]) }
        }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 44)
      }
    }.frame(height: 44)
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
