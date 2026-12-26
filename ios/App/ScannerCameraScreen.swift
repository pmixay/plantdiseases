import PhotosUI
import SwiftUI
import UIKit

/// The camera page (fragment_camera.xml, CameraFragment), shared by the scan tab, species
/// identification and a plant's own scan as on Android: the live picture edge to edge, the
/// rule-of-thirds guide when it is turned on, the offline strip at the top, the zoom pill,
/// and the gallery, shutter and flash buttons floating as Liquid Glass over the dark fade of
/// `bg_camera_panel`. Without camera access the page says so and offers "Allow Camera". A
/// photo, taken or picked, goes to `photo` for cropping.
struct ScannerCameraScreen: View {
  @EnvironmentObject var s: Store
  @State private var liveAdmin = false
  @State private var live = false
  @StateObject private var camera = ScannerCamera()
  @ObservedObject private var network = ScannerConnectivity.shared
  /// Android reads this key (`grid_overlay_enabled`, off by default) for the thirds guide.
  @AppStorage("grid_overlay_enabled") private var grid = false
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Species identification: no on-device model, and the offline strip says a connection
  /// is needed.
  var identify: Bool = false
  /// False while the crop or analysis screen covers the camera: the camera is closed then.
  var active: Bool = true
  /// The name of the plant this scan is for (PlantScanActivity, `ARG_PLANT_NAME`): the page
  /// shows `close` and "For <plant>" at the top, the scan always runs on the server, and
  /// offline the photo is refused, as on Android. Nil on the scan tab and in identification.
  var plant: String? = nil
  /// The plant itself: a live scan started here joins it.
  var plantID: UUID? = nil
  /// The close button of a plant's scan (`close_scan`).
  var close: (() -> Void)? = nil
  let photo: (UIImage) -> Void

  @State private var asked = false
  @State private var picking = false
  @State private var item: PhotosPickerItem?
  @State private var zoomText: String?
  @State private var zoomShown = 0
  @State private var flash = false
  @State private var busy = false
  @State private var lastTap = Date.distantPast
  @State private var toast: String?
  @State private var turn: Double = 0
  @State private var core: CGFloat = 0
  @State private var dip: CGFloat = 1

  var body: some View {
    ZStack {
      ScannerPreview(camera: camera, zoomed: showZoom).ignoresSafeArea()
      if grid && !needsPermission { ScannerGrid().ignoresSafeArea() }
      VStack(spacing: 0) {
        if !network.online { OfflineNotice(text: offlineText) }
        if let plant { targetRow(plant) }
        if eligible && LeafAccess(open: s.liveOpen, admin: liveAdmin).scan {
          HStack {
            if !s.demo { Spacer() }
            livePill
            if s.demo { Spacer() }
          }.padding(Space.md)
        }
        if needsPermission {
          permissionPage
        } else {
          Spacer(minLength: 0)
          zoomPill
        }
        controls
      }
      if flash {
        Color.white.opacity(0.7).ignoresSafeArea().allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .background(Color.black.ignoresSafeArea())
    .snackbar($toast)
    .leafStaff($liveAdmin, shown: eligible)
    .fullScreenCover(isPresented: $live, onDismiss: liveClosed) { LeafLiveScreen(plantID: plantID) }
    .photosPicker(isPresented: $picking, selection: $item, matching: .images)
    .onAppear { activate() }
    .onDisappear { camera.stop() }
    .onChange(of: active) { _, now in
      if now { activate() } else { camera.stop() }
    }
    .onChange(of: phase) { _, now in
      if now == .active { activate() } else { camera.stop() }
    }
    .onChange(of: camera.failed) { _, failed in
      if failed { toast = s.r("camera_error") }
    }
    .onChange(of: item) { _, picked in
      if let picked { load(picked) }
    }
  }

  // MARK: pieces

  private var eligible: Bool {
    !identify && active && !live && (plantID != nil || s.tab == 2) && phase == .active
  }

  /// A plant's live scan ends on the plant's page, as its photo scan does.
  private func liveClosed() {
    if plantID == nil { activate() } else { close?() }
  }

  /// `btn_live_scan`: the icon and its name on the camera pill.
  private var livePill: some View {
    Button {
      guard !busy else { return }
      camera.stop()
      live = true
    } label: {
      HStack(spacing: Space.sm) {
        Icon("ic_live_scan", size: 22)
        Text(s.r("live_scan_open")).appFont(.bodyMedium)
      }
      .foregroundStyle(Color.white)
      .padding(.horizontal, Space.lg).frame(minHeight: 48)
      .contentShape(Capsule())
    }
    .glassCapsule(tint: tone("camera_control_scrim"), interactive: true)
    .environment(\.colorScheme, .dark)
    .accessibilityIdentifier("openLive")
  }

  private var needsPermission: Bool { !s.demo && camera.access == .denied }

  private var offlineText: String {
    if identify { return s.r("offline_notice_needs_connection") }
    // A plant's scan never runs on the phone (CameraFragment.applyOfflineScanState).
    return plant == nil && s.aqua.installed
      ? s.r("offline_notice_scan_on_device") : s.r("offline_notice_scan_unavailable")
  }

  /// `scan_target` of a plant's scan, 12 from the edges: the 48pt close button at the start
  /// and "For <plant>" at the end in white 16 on the camera pill, one line, at most 216 wide.
  private func targetRow(_ name: String) -> some View {
    HStack(spacing: 0) {
      scrimButton(size: 48, action: { close?() }) {
        Icon("ic_close", size: 24)
      }
      .accessibilityLabel(Text(s.r("cancel")))
      .accessibilityIdentifier("plantScanClose")
      Spacer(minLength: Space.md)
      Text(s.r("scan_for_plant", name))
        .appFont(size: TextSize.titleSmall).foregroundStyle(Color.white)
        .lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, Space.lg).padding(.vertical, 10)
        .glassCapsule(tint: tone("camera_control_scrim"))
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 216, alignment: .trailing)
        .accessibilityIdentifier("plantScanTarget")
    }
    .padding(Space.md)
  }

  /// The permission page: `ic_camera_permission` 80pt in `primary`, the line in 16 medium,
  /// and "Allow Camera", on the `surface` colour above the controls.
  private var permissionPage: some View {
    VStack(spacing: 0) {
      Icon("ic_camera_permission", size: 80).foregroundStyle(tone("primary"))
      Text(s.r("camera_permission_needed"))
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .padding(.top, Space.lg)
      Button {
        Task {
          await camera.requestAccess()
          activate()
        }
      } label: {
        Text(s.r("grant_permission"))
      }
      .appButton(.filled)
      .accessibilityIdentifier("grantCamera")
      .padding(.top, Space.lg)
    }
    .padding(.horizontal, Space.xl2)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(tone("surface"))
  }

  /// The zoom ratio while pinching, gone two seconds after the last change.
  @ViewBuilder private var zoomPill: some View {
    HStack {
      Spacer(minLength: 0)
      if let zoomText {
        PhotoChip(zoomText).transition(.opacity)
      }
    }
    .padding(.trailing, Space.lg).padding(.bottom, Space.lg)
    .animation(.easeOut(duration: 0.3), value: zoomText)
  }

  /// Gallery, shutter and flash in one row, the shutter in the middle; the flash keeps its
  /// place when the camera has none, so the shutter stays centred. Gallery and flash are the
  /// 56pt round scrim buttons with white icons; the row sits on the panel's dark fade.
  private var controls: some View {
    GlassGroup(spacing: Space.lg) {
      HStack(spacing: 0) {
        scrimButton(size: 56, action: openGallery) {
          Icon("ic_gallery", size: 24)
        }
        .accessibilityLabel(Text(s.r("gallery")))
        .accessibilityIdentifier("library")
        Spacer(minLength: Space.lg)
        shutter
        Spacer(minLength: Space.lg)
        scrimButton(size: 56, action: toggleTorch) {
          Icon(camera.torchOn ? "ic_flash_on" : "ic_flash_off", size: 24)
        }
        .opacity(camera.hasTorch ? 1 : 0)
        .disabled(!camera.hasTorch)
        .accessibilityHidden(!camera.hasTorch)
        .accessibilityLabel(Text(s.r("flash")))
        .accessibilityIdentifier("flash")
      }
    }
    .padding(.horizontal, Space.xl2)
    .padding(.top, Space.xl)
    .padding(.bottom, Space.md)
    .background { panelFade }
  }

  /// `bg_camera_panel`: black from 60% at the bottom edge to clear at the top of the
  /// controls, down to the bottom of the screen, so the white icons read on bright leaves.
  private var panelFade: some View {
    LinearGradient(
      colors: [Color.black.opacity(0), Color.black.opacity(0.6)], startPoint: .top,
      endPoint: .bottom
    )
    .ignoresSafeArea(edges: .bottom)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// A round control over the camera (`bg_camera_pill`): a white icon on glass darkened with
  /// `camera_control_scrim`, kept dark in light mode and before iOS 26 as well.
  private func scrimButton<Label: View>(
    size: CGFloat, action: @escaping () -> Void, @ViewBuilder label: () -> Label
  ) -> some View {
    let icon = label()
    return Button(action: action) {
      icon.foregroundStyle(Color.white)
        .frame(width: size, height: size)
        .contentShape(Circle())
    }
    .glassCapsule(tint: tone("camera_control_scrim"), interactive: true)
    .environment(\.colorScheme, .dark)
  }

  /// The 72pt shutter in `primary` with Android's ring icon: on a tap the ring turns a
  /// quarter while its hole closes and reopens, and the button dips.
  private var shutter: some View {
    Button(action: shoot) {
      ZStack {
        Icon("ic_scan_shutter", size: 36)
        Circle().frame(width: 13, height: 13).scaleEffect(core)
      }
      .foregroundStyle(tone("on_primary"))
      .rotationEffect(.degrees(turn))
      .frame(width: 48, height: 48)
    }
    .glassButton(prominent: true)
    .buttonBorderShape(.circle)
    .controlSize(.large)
    .scaleEffect(dip)
    .disabled(busy)
    .accessibilityLabel(Text(s.r("take_photo")))
    .accessibilityIdentifier(identify ? "identify" : "camera")
  }

  // MARK: camera

  /// Opens the camera, asking for it the first time this page is shown. Demo mode has no
  /// camera and never asks.
  private func activate() {
    guard active, !live, !s.demo, phase == .active else { return }
    camera.refreshAccess()
    if camera.access == .unknown && !asked {
      asked = true
      Task {
        await camera.requestAccess()
        camera.start()
      }
    } else {
      camera.start()
    }
    busy = false
  }

  private func showZoom(_ factor: CGFloat) {
    zoomText = ScannerModelChoice.zoomLabel(Double(factor))
    zoomShown += 1
    let shown = zoomShown
    Task {
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      if shown == zoomShown { zoomText = nil }
    }
  }

  private func toggleTorch() {
    camera.setTorch(!camera.torchOn)
  }

  /// True, with the toast Android shows, when this photo has nowhere to go offline:
  /// identification and a plant's scan always need the server, the scan tab needs Aqua.
  private func refusedOffline() -> Bool {
    let online = network.online
    let serverOnly = identify || plant != nil
    if online || (!serverOnly && s.aqua.installed) { return false }
    toast = serverOnly ? s.r("offline_action_unavailable") : s.r("offline_scan_needs_model")
    return true
  }

  private func shoot() {
    let now = Date()
    guard now.timeIntervalSince(lastTap) >= ScannerModelChoice.shutterDebounce else { return }
    lastTap = now
    if refusedOffline() || busy { return }
    guard !s.demo, camera.access == .granted else { return }
    busy = true
    playShutter()
    camera.capture { data in
      busy = false
      guard let data, let image = UIImage(data: data) else {
        toast = s.r("capture_error")
        return
      }
      photo(image)
    }
  }

  private func playShutter() {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    withAnimation(.easeOut(duration: 0.05)) { flash = true }
    Task {
      try? await Task.sleep(nanoseconds: 50_000_000)
      withAnimation(.easeIn(duration: 0.1)) { flash = false }
    }
    guard !reduceMotion else { return }
    withAnimation(.easeInOut(duration: 0.15)) {
      dip = 0.93
      core = 1
      turn += 90
    }
    Task {
      try? await Task.sleep(nanoseconds: 150_000_000)
      withAnimation(.easeOut(duration: 0.23)) {
        dip = 1
        core = 0
      }
    }
  }

  // MARK: gallery

  private func openGallery() {
    if refusedOffline() { return }
    picking = true
  }

  /// The picked photo goes to the cropper; one that cannot be read says so.
  private func load(_ picked: PhotosPickerItem) {
    Task {
      let data = try? await picked.loadTransferable(type: Data.self)
      item = nil
      if let data, let image = UIImage(data: data) {
        photo(image)
      } else {
        toast = s.r("image_load_error")
      }
    }
  }
}
