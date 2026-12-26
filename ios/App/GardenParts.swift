import SwiftUI

// Pieces the Garden tab, the room screen and the plant screen share: garden photos from
// disk, Android's relative dates and health words, room icons, the room card
// (item_room_card), the plant card (item_plant_card), the "Do today" card, the room dialogs
// (RoomDialogs.kt) and the route that opens a new plant in its room.

extension Store {
  /// A file of the garden folder (scan photos and cover photos live there).
  func gardenFile(_ name: String) -> URL { root.appendingPathComponent(name) }

  /// RoomPresets.iconFor: a room's icon by its name (a preset's label or key), `ic_room`
  /// for any other name and for the unassigned bucket (nil).
  func roomIcon(_ name: String?) -> String {
    RoomIcons.icon(forRoom: name) { r($0) }
  }

  /// ImageUtils.formatRelativeDate: today, yesterday, "N days ago" up to a month, then the
  /// date and time.
  func relativeDay(_ date: Date, now: Date = Date()) -> String {
    let days = PlantDetailRules.daysAgo(date, now: now)
    switch days {
    case 0: return r("date_today")
    case 1: return r("date_yesterday")
    case 2...30: return r("date_days_ago", days)
    default:
      let format = DateFormatter()
      format.dateFormat = "dd.MM.yyyy HH:mm"
      format.locale = Locale(identifier: locale)
      return format.string(from: date)
    }
  }

  /// ImageUtils.formatRelativeTime: "Just now", "5 min ago", "2 hr ago", then the day as
  /// `relativeDay` words it. A date ahead of the clock reads "Just now".
  func relativeTime(_ date: Date, now: Date = Date()) -> String {
    let seconds = Int(now.timeIntervalSince(date))
    let minutes = seconds / 60
    let hours = seconds / 3600
    if seconds < 60 { return r("time_just_now") }
    if minutes < 60 { return r("time_minutes_ago", minutes) }
    if hours < 24 { return r("time_hours_ago", hours) }
    return relativeDay(date, now: now)
  }

  /// PlantHealthUi.labelRes: the status word. An unknown status says whether the plant was
  /// ever scanned.
  func healthLabel(_ health: Health, scanCount: Int) -> String {
    switch health.status {
    case .healthy: return r("plant_status_healthy")
    case .watch: return r("plant_status_watch")
    case .poor: return r("plant_status_poor")
    case .treatment: return r("plant_status_treatment")
    case .recovering: return r("plant_status_recovering")
    case .unknown: return scanCount == 0 ? r("plant_status_no_scans") : r("plant_status_need_scans")
    }
  }
}

/// PlantHealthUi.colorRes: green doing well, amber unsure, red a problem or under treatment.
func gardenHealthTone(_ status: Health.Status) -> Color {
  switch status {
  case .healthy, .recovering: return tone("healthy_green")
  case .watch: return tone("warning_amber")
  case .poor, .treatment: return tone("disease_red")
  case .unknown: return tone("on_surface")
  }
}

/// A garden photo read from disk off the main thread, cropped to fill. Without a photo (or
/// while it loads) it shows Android's thumbnail placeholder: `ic_garden` in `primary` on
/// `bg_thumb_rounded`.
struct GardenThumb: View {
  @EnvironmentObject var s: Store
  let file: String?
  var size: CGFloat = 56
  var corner: CGFloat = Radius.md
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        tone("icon_bg")
        Icon("ic_garden", size: size * 0.42).foregroundStyle(leaf)
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    .accessibilityHidden(true)
    .task(id: file) { await load() }
  }

  private func load() async {
    guard let file else {
      image = nil
      return
    }
    let url = s.gardenFile(file)
    let side = size * 3
    let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
      guard let full = UIImage(contentsOfFile: url.path) else { return nil }
      return full.preparingThumbnail(of: CGSize(width: side, height: side)) ?? full
    }.value
    image = loaded
  }
}

/// item_room_card: the room on `surface_container`, its icon in a circle, the name, the plant
/// count pill, then up to three photos (or, when none of its plants has one, the newest
/// plant's name) and a "+N" tile, or the "no plants yet" hint for an empty room.
struct GardenRoomCard: View {
  @EnvironmentObject var s: Store
  let room: GardenRoomSummary

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Space.md) {
        IconBadge(icon: s.roomIcon(room.name), size: 44, iconSize: 24)
        Text(room.name ?? s.r("plant_room_unassigned"))
          .appFont(size: TextSize.title, weight: .medium).foregroundStyle(ink).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_right", size: 18).foregroundStyle(mutedInk)
      }
      Text(s.rq("room_plants_count", room.plantIDs.count))
        .appFont(.bodySmall).foregroundStyle(ink)
        .padding(.horizontal, Space.sm).padding(.vertical, Space.xxs)
        .background(tone("surface_variant"), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.leading, 56).padding(.top, Space.xs)
      if room.plantIDs.isEmpty {
        HStack(spacing: Space.xs) {
          Icon("ic_add", size: 16).foregroundStyle(mutedInk)
          Text(s.r("room_empty_plants")).appFont(.bodySmall).foregroundStyle(ink)
        }
        .padding(.top, Space.sm)
      } else {
        thumbs.padding(.top, Space.md)
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
    .background(
      tone("surface_container"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    )
    .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
  }

  private var thumbs: some View {
    HStack(spacing: Space.sm) {
      ForEach(room.thumbnails, id: \.self) { file in GardenThumb(file: file) }
      if room.thumbnails.isEmpty {
        // No plant here has a photo: the newest one's name by the garden icon.
        HStack(spacing: Space.sm) {
          Icon("ic_garden", size: 24).foregroundStyle(tone("primary_dark"))
          Text(firstPlantName).appFont(.body).foregroundStyle(ink).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
      }
      let more = room.plantIDs.count - max(room.thumbnails.count, 1)
      if more > 0 {
        Text(s.r("room_plus_more", more)).appFont(.bodySmall).foregroundStyle(ink)
          .frame(width: 56, height: 56)
          .background(tone("icon_bg"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
      }
    }
  }

  private var firstPlantName: String {
    room.plantIDs.first.flatMap { s.garden.plant($0)?.name } ?? ""
  }
}

/// item_plant_card: a white card with the 96pt photo and its health dot, the name (18
/// medium) and the health line in the status colour, and a chevron.
struct GardenRow: View {
  @EnvironmentObject var s: Store
  let plant: Plant

  var body: some View {
    let health = s.garden.health(plant.id)
    let count = s.garden.readings(of: plant.id).count
    HStack(spacing: Space.lg) {
      GardenThumb(file: s.garden.photoName(of: plant.id), size: 96)
        .overlay(alignment: .topTrailing) {
          if health.status != .unknown {
            Circle().fill(gardenHealthTone(health.status))
              .overlay(Circle().strokeBorder(tone("surface"), lineWidth: 2))
              .frame(width: 14, height: 14).padding(Space.xs)
          }
        }
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(plant.name).appFont(size: 18, weight: .medium).foregroundStyle(ink).lineLimit(1)
        Text(line(health, count: count))
          .appFont(size: TextSize.bodySmall, weight: .medium)
          .foregroundStyle(gardenHealthTone(health.status)).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Icon("ic_chevron_right", size: 18).foregroundStyle(mutedInk)
    }
    .plainCard()
    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
    .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
  }

  /// "Healthy, 92%", or the status word alone without a score.
  private func line(_ health: Health, count: Int) -> String {
    let label = s.healthLabel(health, scanCount: count)
    guard let score = health.score else { return label }
    return label + ", \(score)%"
  }
}

/// The "Do today" card of the Garden tab: today's queue with its one-tap rows (the rows are
/// the care calendar's own) under a title and the "3 tasks, 1 overdue" line. The tab shows
/// it only while something is open today.
struct GardenDoTodayCard: View {
  @EnvironmentObject var s: Store
  let today: CareDay
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("garden_do_today_title")).appFont(size: TextSize.titleSmall, weight: .medium)
        .foregroundStyle(ink).accessibilityAddTraits(.isHeader)
      Text(subtitle(today, now: now)).appFont(.bodySmall).foregroundStyle(ink)
        .padding(.top, Space.xxs)
      if today.openCount > 0 {
        VStack(alignment: .leading, spacing: Space.md) {
          CareTasks(day: today, today: true)
        }
        .padding(.top, Space.md)
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
  }

  private func subtitle(_ day: CareDay, now: Date) -> String {
    let total = day.openCount
    if total == 0 { return s.r("calendar_all_caught_up") }
    let start = Calendar.current.startOfDay(for: now)
    let late = day.jobs.filter(\.overdue).count
      + day.checks.filter { !$0.step.done && $0.step.date < start }.count
    let tasks = s.rq("care_tasks_count", total)
    if late == 0 { return tasks }
    return s.r("garden_do_today_summary", tasks, s.rq("garden_do_today_overdue_count", late))
  }
}

/// RoomDialogs.showRoomNameDialog: add a room (`existing` nil) or rename one. The name must
/// not be blank and no other room may have it. `done` gets the saved name.
struct RoomNameSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let existing: String?
  var done: (String) -> Void = { _ in }
  @State private var name: String
  @State private var error: String?

  init(existing: String?, done: @escaping (String) -> Void = { _ in }) {
    self.existing = existing
    self.done = done
    _name = State(initialValue: existing ?? "")
  }

  var body: some View {
    FormSheet(
      existing == nil ? s.r("room_add") : s.r("room_rename"), confirm: s.r("save"),
      cancel: { dismiss() }, done: save
    ) {
      OutlinedField(
        label: s.r("room_name_hint"), text: $name, error: error, limit: GardenRooms.nameLimit,
        identifier: "roomName")
    }
  }

  private func save() {
    var result = GardenRooms.NameResult.blank
    let ok = s.update { garden in
      if let existing {
        result = garden.renameRoom(existing, to: name)
      } else {
        result = garden.addRoom(name)
      }
    }
    guard ok else { return }
    switch result {
    case .success(let saved):
      done(saved)
      dismiss()
    case .blank: error = s.r("plant_name_required")
    case .taken: error = s.r("room_name_taken")
    case .notFound:
      done(existing ?? "")
      dismiss()
    }
  }
}

/// RoomDialogs.confirmDeleteRoomDialog: the room's name as the title, what happens to its
/// plants, Cancel and Delete room.
struct RoomDeleteConfirm: ViewModifier {
  @EnvironmentObject var s: Store
  @Binding var room: String?
  var deleted: () -> Void = {}

  func body(content: Content) -> some View {
    content.alert(
      room ?? "",
      isPresented: Binding(get: { room != nil }, set: { if !$0 { room = nil } })
    ) {
      Button(s.r("cancel"), role: .cancel) { room = nil }
      Button(s.r("room_delete"), role: .destructive) {
        if let name = room, s.update({ $0.deleteRoom(name) }) { deleted() }
        room = nil
      }
    } message: {
      Text(s.r("room_delete_confirm"))
    }
  }
}

/// A plant just added from the Garden tab or a room, opened in the room its form chose
/// (openCreatedPlant): that room's screen with the plant's page on top, so going back from
/// the plant lands in its room.
struct GardenOpening: Hashable, Identifiable {
  let plantID: UUID
  /// The room as the garden spells it; nil for the unassigned bucket.
  let room: String?
  var id: UUID { plantID }

  init(_ plant: Plant, garden: Garden) {
    plantID = plant.id
    let typed = plant.room.trimmingCharacters(in: .whitespacesAndNewlines)
    room = typed.isEmpty ? nil : (garden.room(named: typed) ?? typed)
  }

  /// Whether this plant's room is the one on screen (nil: the unassigned bucket).
  func isIn(_ shown: String?) -> Bool {
    GardenRooms.key(room ?? "") == GardenRooms.key(shown ?? "")
  }
}
