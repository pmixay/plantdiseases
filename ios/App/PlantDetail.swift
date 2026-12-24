import PhotosUI
import SwiftUI

// The plant screen (PlantDetailActivity): the bar's plant doctor and delete buttons, the
// header (DetailHeaderController) with its cover button, the four action tiles, then the
// Overview, Care, Lunar and Gallery tabs. Overview ends with the scan timeline and the
// journal. The tabs' cards live in PlantDetailOverview.swift, PlantDetailCare.swift and
// PlantHistory.swift; the journal sheet in PlantJournalEditor.swift.

/// The plant screen's tabs, in Android's order.
enum PlantDetailTab: Int, CaseIterable, Hashable {
  case overview, care, lunar, gallery
}

/// Photos the full-screen viewer opens: garden files and the page to start on.
struct PlantPhotoSet: Identifiable {
  let id = UUID()
  let files: [String]
  var start = 0
}

/// Two garden photos for the before and after screen.
struct PlantPhotoPair: Identifiable {
  let id = UUID()
  let before: String
  let after: String
}

/// `plant_live_scan_button`, under the action tiles: shown only to whom the live scan is open.
private struct PlantLiveButton: View {
  @EnvironmentObject private var s: Store
  let plantID: UUID
  @State private var admin = false
  @State private var live = false

  var body: some View {
    VStack(spacing: 0) {
      if LeafAccess(open: s.liveOpen, admin: admin).scan {
        Button { live = true } label: { ButtonLabel(s.r("live_scan_badge"), icon: "ic_live_scan") }
          .appButton(.tonal, fullWidth: true).padding(.top, Space.sm)
          .accessibilityIdentifier("plantOpenLive")
      }
    }
    .leafStaff($admin, shown: !live)
    .fullScreenCover(isPresented: $live) { LeafLiveScreen(plantID: plantID) }
  }
}

struct PlantDetail: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) var dismiss
  let plantID: UUID
  @State private var tab = PlantDetailTab.overview
  @State private var message: String?
  @State private var deleting: Plant?
  @State private var more = false
  @State private var schedule = false
  @State private var logging: PlantJournalKind?
  @State private var doctor: Scan?
  @State private var scanning = false
  @State private var coverChoice = false
  @State private var pickingCover = false
  @State private var coverItem: PhotosPickerItem?
  @State private var viewer: PlantPhotoSet?
  @State private var compare: PlantPhotoPair?

  init(plantID: UUID) { self.plantID = plantID }

  var body: some View {
    Group {
      if let plant = s.garden.plant(plantID) {
        page(plant)
      } else {
        VStack(spacing: Space.md) {
          Icon("ic_garden", size: 40).foregroundStyle(leaf)
          Text(s.r("plant_no_longer_available")).appFont(.body).foregroundStyle(ink)
            .multilineTextAlignment(.center)
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).pageBackground()
      }
    }
    .snackbar($message)
  }

  private func page(_ plant: Plant) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        PlantDetailHeader(plant: plant, open: { openHero() }, chooseCover: { chooseCover(plant) })
        PlantActionTiles { action in run(action) }
          .padding(.top, Space.md)
        PlantLiveButton(plantID: plant.id)
        SegmentedChoice(
          options: PlantDetailTab.allCases, selection: $tab, label: { tabTitle($0) }
        )
        .padding(.top, Space.lg)
        .accessibilityIdentifier("plantTabs")
        content(plant).padding(.top, Space.lg)
      }
      .padding(.horizontal, Space.gutter).padding(.bottom, Space.xl3)
    }
    .pageBackground()
    .navigationTitle(plant.name)
    .pushedPage()
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      // Android's toolbar has no title here: the name is the header's. The bar keeps the
      // title for VoiceOver and the back stack only.
      ToolbarItem(placement: .principal) { Text(plant.name).hidden() }
      ToolbarItemGroup(placement: .primaryAction) { barButtons(plant) }
    }
    .sheet(isPresented: $more) {
      PlantMoreSheet { action in
        more = false
        // The next sheet waits for this one to close.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { run(action) }
      }
      .presentationDetents([.medium])
    }
    .sheet(isPresented: $schedule) { ReminderScheduleSheet(plantID: plantID) }
    .sheet(item: $logging) { kind in
      PlantJournalEditor(log: kind) { text in logged(kind, text) }
    }
    .sheet(item: $doctor) { scan in
      DoctorView(scan: scan).signInGate()
    }
    .navigationDestination(isPresented: $scanning) { PlantScanView(plantID: plant.id) }
    .fullScreenCover(item: $viewer) { set in
      PhotoViewer(files: set.files.map(s.gardenFile), start: set.start)
    }
    .fullScreenCover(item: $compare) { pair in
      PhotoCompareView(before: s.gardenFile(pair.before), after: s.gardenFile(pair.after))
    }
    // chooseCover: with a cover of its own the plant asks whether to replace or clear it.
    .confirmationDialog(
      s.r("cover_photo_set"), isPresented: $coverChoice, titleVisibility: .hidden
    ) {
      Button(s.r("cover_photo_set")) { pickingCover = true }
      Button(s.r("cover_photo_clear")) { clearCover(plant) }
      Button(s.r("cancel"), role: .cancel) {}
    }
    .photosPicker(isPresented: $pickingCover, selection: $coverItem, matching: .images)
    .onChange(of: coverItem) { _, item in
      guard let item else { return }
      coverItem = nil
      Task { await saveCover(item) }
    }
    .modifier(PlantDeleteConfirm(plant: $deleting) { dismiss() })
  }

  @ViewBuilder private func content(_ plant: Plant) -> some View {
    switch tab {
    case .overview:
      PlantOverviewTab(plant: plant, addObservation: { logging = .note }, message: $message) {
        files, start in
        viewer = PlantPhotoSet(files: files, start: start)
      }
    case .care:
      PlantCareTab(
        plant: plant, message: $message, openSchedule: { schedule = true },
        openCamera: scanForPlant)
    case .lunar:
      VStack(alignment: .leading, spacing: Space.md) {
        PlantSectionLabel(text: s.r("lunar_title"))
        PlantLunar(plant: plant)
      }
    case .gallery:
      PlantGallery(plantID: plant.id, message: $message) { files, start in
        viewer = PlantPhotoSet(files: files, start: start)
      } compare: { before, after in
        compare = PlantPhotoPair(before: before, after: after)
      }
    }
  }

  private func tabTitle(_ tab: PlantDetailTab) -> String {
    switch tab {
    case .overview: return s.r("plant_tab_overview")
    case .care: return s.r("plant_tab_care")
    case .lunar: return s.r("plant_tab_lunar")
    case .gallery: return s.r("plant_tab_gallery")
    }
  }

  /// activity_plant_detail's toolbar: the plant doctor (`ic_doctor_chat` in its own green) and
  /// delete. The doctor talks about a diagnosis, so it needs one of this plant's scans.
  @ViewBuilder private func barButtons(_ plant: Plant) -> some View {
    if let scan = s.garden.latestReading(of: plant.id) {
      Button {
        doctor = scan
      } label: {
        Icon("ic_doctor_chat", size: 28).foregroundStyle(leaf)
      }
      .accessibilityLabel(Text(s.r("doctor_title")))
      .accessibilityIdentifier("plantDoctor")
    }
    Button {
      deleting = plant
    } label: {
      Icon("ic_delete", size: 24).foregroundStyle(tone("toolbar_title"))
    }
    .accessibilityLabel(Text(s.r("delete_plant")))
    .accessibilityIdentifier("plantDelete")
  }

  private func run(_ action: PlantAction) {
    switch action {
    case .log(let kind): logging = kind
    case .newScan: scanForPlant()
    case .more: more = true
    case .reminders: schedule = true
    }
  }

  private func openHero() {
    let files = s.garden.heroPhotos(of: plantID)
    if !files.isEmpty { viewer = PlantPhotoSet(files: files) }
  }

  /// "Scan" pushes the plant's own camera (PlantScanView, Android's PlantScanActivity): camera,
  /// crop and analysis for this plant, then back here with the accepted result attached.
  private func scanForPlant() {
    scanning = true
  }

  /// chooseCover: without a cover of its own the picker opens at once.
  private func chooseCover(_ plant: Plant) {
    if plant.cover == nil {
      pickingCover = true
    } else {
      coverChoice = true
    }
  }

  /// A logged action: the journal entry, then for watering and feeding the schedule moves on
  /// and the snackbar says when the next reminder comes.
  private func logged(_ kind: PlantJournalKind, _ text: String) -> Bool {
    var interval: Int?
    let ok = s.update { garden in
      garden.addJournal(kind, text: text, to: plantID)
      guard let plant = garden.plant(plantID) else { return }
      switch kind {
      case .watering:
        garden.markWatered(plantID)
        interval = plant.interval
      case .fertilising where plant.feeds:
        garden.markFed(plantID)
        interval = plant.fertilizeInterval
      default: break
      }
    }
    guard ok else { return false }
    if let interval {
      s.scheduleCare(plantID)
      message = s.rq("care_reminder_rescheduled", interval)
    }
    return true
  }

  private func clearCover(_ plant: Plant) {
    let old = plant.cover
    if s.update({ $0.setCover(nil, of: plantID) }), let old {
      try? FileManager.default.removeItem(at: s.gardenFile(old))
    }
  }

  /// The picked photo is stored as a JPEG in the garden folder and becomes the cover.
  private func saveCover(_ item: PhotosPickerItem) async {
    guard let data = try? await item.loadTransferable(type: Data.self),
      let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.85)
    else {
      message = s.r("image_load_error")
      return
    }
    let name = "cover-" + UUID().uuidString + ".jpg"
    do {
      try jpeg.write(to: s.gardenFile(name), options: .atomic)
    } catch {
      s.report(error)
      return
    }
    let old = s.garden.plant(plantID)?.cover
    if s.update({ $0.setCover(name, of: plantID) }) {
      if let old { try? FileManager.default.removeItem(at: s.gardenFile(old)) }
      message = s.r("cover_photo_updated")
    } else {
      try? FileManager.default.removeItem(at: s.gardenFile(name))
    }
  }
}

/// What the action tiles and the More sheet ask for.
enum PlantAction: Hashable {
  case log(PlantJournalKind)
  case newScan
  case more
  case reminders
}

extension PlantJournalKind: Identifiable {
  var id: String { rawValue }
}

/// DetailHeaderController.buildHeader: the cover (160 high, opens the viewer) with the cover
/// button on it, the name in 30 black (the cover button beside it when there is no photo),
/// the species, the room, the health pill and the counters that are not zero.
struct PlantDetailHeader: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  var open: () -> Void
  var chooseCover: () -> Void

  var body: some View {
    let health = s.garden.health(plant.id)
    let readings = s.garden.readings(of: plant.id).count
    let file = s.garden.photoName(of: plant.id)
    let counters = self.counters
    VStack(alignment: .leading, spacing: 0) {
      if let file {
        Button(action: open) {
          PlantCover(file: file)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(s.r("result_photo_open_cd")))
        .overlay(alignment: .bottomTrailing) {
          // Over the photo the button floats, so it is glass.
          Button(action: chooseCover) {
            Icon("ic_gallery", size: 24).foregroundStyle(ink).frame(width: 32, height: 32)
          }
          .glassButton().buttonBorderShape(.circle).controlSize(.large)
          .accessibilityLabel(Text(s.r("cover_photo_set")))
          .accessibilityIdentifier("plantCover")
          .padding(10)
        }
      }
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Space.sm) {
          Text(plant.name).appFont(size: 30, weight: .black).foregroundStyle(ink).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
          if file == nil {
            Button(action: chooseCover) {
              IconBadge(icon: "ic_gallery", size: 48, iconSize: 24, tint: ink)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(s.r("cover_photo_set")))
            .accessibilityIdentifier("plantCover")
          }
        }
        Text(species).appFont(size: 15, weight: .regular).foregroundStyle(ink).lineLimit(1)
          .padding(.top, Space.xs)
        if let room {
          HStack(spacing: 6) {
            Icon("ic_room", size: 24).foregroundStyle(mutedInk)
            Text(room).appFont(.body).foregroundStyle(ink).lineLimit(1)
          }
          .padding(.top, 6)
          .accessibilityElement(children: .combine)
        }
        HStack(spacing: 6) {
          Icon("ic_healthy", size: 16).foregroundStyle(gardenHealthTone(health.status))
          Text(healthText(health, readings: readings))
            .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink)
        }
        .padding(.horizontal, Space.md).padding(.vertical, 6)
        .background(tone("surface_variant"), in: Capsule())
        .padding(.top, Space.md)
        if !counters.isEmpty {
          HStack(spacing: Space.sm) {
            ForEach(Array(counters.enumerated()), id: \.offset) { _, text in stat(text) }
          }
          .padding(.top, 14)
        }
      }
      .padding(.horizontal, Space.xs).padding(.top, Space.lg)
    }
    .padding(.bottom, Space.md)
  }

  private var species: String {
    if !plant.species.isEmpty { return plant.species }
    if let name = plant.scientificName, !name.isEmpty { return name }
    return s.r("plant_species_unknown")
  }

  /// The plant's room as the garden spells it, nil when it has none.
  private var room: String? {
    let name = plant.room.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return nil }
    return s.garden.room(named: name) ?? name
  }

  /// A plant never scanned shows only "No scans yet"; otherwise the label with its score.
  private func healthText(_ health: Health, readings: Int) -> String {
    let label = s.healthLabel(health, scanCount: readings)
    if readings == 0 { return label }
    if let score = health.score { return s.r("plant_health_header_score", label, score) }
    return s.r("plant_health_header_status", label)
  }

  /// "3 scans", "2 entries", "1 watering": only the counts above zero.
  private var counters: [String] {
    var texts = [String]()
    let scans = s.garden.acceptedScans(of: plant.id).count
    if scans > 0 { texts.append(s.rq("scan_count", scans)) }
    let entries = plant.journal?.count ?? 0
    if entries > 0 { texts.append(s.rq("plant_entry_count", entries)) }
    let waterings = s.garden.wateringCount(of: plant.id)
    if waterings > 0 { texts.append(s.rq("plant_watering_count", waterings)) }
    return texts
  }

  /// statPill: the count and its word in 14 bold, centred on `bg_stat_pill`.
  private func stat(_ text: String) -> some View {
    Text(text).appFont(size: TextSize.body, weight: .bold).foregroundStyle(ink)
      .multilineTextAlignment(.center).lineLimit(2)
      .frame(maxWidth: .infinity)
      .padding(10)
      .background(tone("surface_variant"), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }
}

/// The 160pt cover, read from disk off the main thread.
struct PlantCover: View {
  @EnvironmentObject var s: Store
  let file: String
  @State private var image: UIImage?

  var body: some View {
    Color.clear
      .frame(maxWidth: .infinity).frame(height: 160)
      .overlay {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          tone("icon_bg")
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
      .task(id: file) {
        let url = s.gardenFile(file)
        image = await Task.detached(priority: .userInitiated) {
          guard let full = UIImage(contentsOfFile: url.path) else { return nil }
          return full.preparingThumbnail(of: CGSize(width: 1200, height: 1200)) ?? full
        }.value
      }
  }
}

/// actionRow: four equal tiles, 66 high, a 24pt icon in `primary` over a 12 medium label.
/// The scan tile reads "Scan" and is announced as "New Scan".
struct PlantActionTiles: View {
  @EnvironmentObject var s: Store
  var run: (PlantAction) -> Void

  var body: some View {
    HStack(spacing: Space.sm) {
      tile(s.r("log_watering"), "ic_watering", .log(.watering), id: "logWatering")
      tile(s.r("add_note"), "ic_note_pencil", .log(.note), id: "addNote")
      tile(
        s.r("tab_scan"), "ic_scan", .newScan, id: "plantNewScan", description: s.r("new_scan"))
      tile(s.r("action_more"), "ic_more_horiz", .more, id: "plantMore")
    }
  }

  private func tile(
    _ label: String, _ icon: String, _ action: PlantAction, id: String, description: String? = nil
  ) -> some View {
    Button {
      run(action)
    } label: {
      VStack(spacing: Space.xs) {
        Icon(icon, size: 24).foregroundStyle(leaf)
        Text(label).appFont(size: TextSize.caption, weight: .medium).foregroundStyle(ink)
          .lineLimit(1).minimumScaleFactor(0.8)
      }
      .frame(maxWidth: .infinity).frame(height: 66)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
      .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(description ?? label))
    .accessibilityIdentifier(id)
  }
}

/// showMoreActionsSheet: Reminders and the rarer logs, each with its icon in a 40pt
/// `bg_icon_circle` and a 16 label.
struct PlantMoreSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  var run: (PlantAction) -> Void

  var body: some View {
    SheetScaffold(s.r("action_more_title"), close: { dismiss() }) {
      VStack(spacing: 0) {
        row(s.r("reminders"), "ic_clock", .reminders)
        row(s.r("log_fertilising"), "ic_treatment", .log(.fertilising))
        row(s.r("log_pruning"), "ic_note_pencil", .log(.pruning))
        row(s.r("log_repotting"), "ic_garden", .log(.repotting))
        row(s.r("log_misting"), "ic_watering", .log(.misting))
      }
    }
  }

  private func row(_ label: String, _ icon: String, _ action: PlantAction) -> some View {
    Button {
      run(action)
    } label: {
      HStack(spacing: Space.lg) {
        IconBadge(icon: icon, size: 40, iconSize: 22)
        Text(label).appFont(size: TextSize.titleSmall, weight: .regular).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, Space.sm)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

extension View {
  /// The plant screen's cards (detail_*_card.xml): `surface`, radius_lg, `card_stroke`.
  func plantDetailCard(padding: CGFloat = Space.lg) -> some View {
    self.padding(.horizontal, padding).padding(.vertical, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
          .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
  }
}
