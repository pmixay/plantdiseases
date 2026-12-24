import SwiftUI

// The plant screen's history, at the end of its Overview tab (the timeline of scans and the
// journal, as in DetailTimelineController and DetailJournalController), and its Gallery tab
// (DetailPhotosController).

/// sectionLabel: an upper-case 12 medium label over a group of the tab.
struct PlantSectionLabel: View {
  @EnvironmentObject var s: Store
  let text: String

  var body: some View {
    Text(text.uppercased(with: Locale(identifier: s.locale)))
      .appFont(size: TextSize.caption, weight: .medium).foregroundStyle(ink)
      .accessibilityAddTraits(.isHeader)
  }
}

/// The Overview tab's history (Android keeps it there since the Lunar tab took History's
/// place): TIMELINE with the scans, then PLANT JOURNAL with the entries.
struct PlantHistorySection: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  @Binding var message: String?
  var open: ([String], Int) -> Void
  @State private var editing: PlantJournalEntry?
  @State private var deleting: PlantJournalEntry?
  @State private var live = [LeafCard]()
  @State private var opened: LeafRecord?

  var body: some View {
    let scans = s.garden.acceptedScans(of: plant.id)
    let timeline = HistoryScan.list(scans, live, filter: .all)
    let journal = s.garden.journal(of: plant.id)
    VStack(alignment: .leading, spacing: Space.md) {
      PlantSectionLabel(text: s.r("timeline"))
      if timeline.isEmpty {
        EmptyState(
          illustration: "illustration_empty_scans", title: s.r("empty_plant_scans_title"),
          text: s.r("empty_plant_scans_hint"))
      } else {
        ForEach(timeline) { item in
          switch item {
          case .photo(let scan): timelineRow(scan, all: scans)
          case .live(let card): liveRow(card)
          }
        }
      }
      PlantSectionLabel(text: s.r("plant_journal")).padding(.top, Space.lg)
      if journal.isEmpty {
        EmptyState(
          illustration: "illustration_empty_reminders", title: s.r("empty_journal_title"),
          text: s.r("empty_journal_hint"))
      } else {
        ForEach(journal) { entry in journalRow(entry) }
      }
    }
    .task(id: s.liveChanges) { await loadLive() }
    .fullScreenCover(item: $opened) { record in
      NavigationStack { LeafResultPage(record: record, close: { opened = nil }) }
    }
    .sheet(item: $editing) { entry in
      PlantJournalEditor(edit: entry) { text in
        if s.update({ $0.updateJournal(entry.id, of: plant.id, text: text) }) {
          message = s.r("entry_updated")
          return true
        }
        return false
      }
    }
    .alert(
      s.r("delete_entry"),
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    ) {
      Button(s.r("cancel"), role: .cancel) { deleting = nil }
      Button(s.r("delete"), role: .destructive) {
        if let entry = deleting, s.update({ $0.deleteJournal(entry.id, of: plant.id) }) {
          message = s.r("entry_deleted")
        }
        deleting = nil
      }
    } message: {
      Text(s.r("delete_entry_confirm"))
    }
  }

  private func loadLive() async {
    live = ((try? await s.leafArchive.list()) ?? []).filter { $0.plant == plant.id }
  }

  /// A live scan of the timeline (`item_plant_live_scan`): its first leaf, the verdict, how many
  /// leaves it rests on and the day. The card opens the result.
  private func liveRow(_ card: LeafCard) -> some View {
    Button {
      Task {
        do { opened = try await s.leafArchive.open(card.id) } catch { message = s.r("live_scan_open_error") }
      }
    } label: {
      HStack(spacing: Space.md) {
        if let data = card.thumbnails.first, let image = UIImage(data: data) {
          Image(uiImage: image).resizable().scaledToFill().frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(s.leafTitle(card.verdict, certain: card.certain))
            .appFont(size: TextSize.titleSmall, weight: .medium).lineLimit(2)
          if card.verdict != nil { Text(s.leafShare(card.share, of: card.checked)).appFont(.bodySmall) }
          Text(s.r("live_scan_saved_line", s.relativeDay(card.date))).appFont(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .foregroundStyle(ink).multilineTextAlignment(.leading).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(14)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
    .accessibilityIdentifier("plantLive")
  }

  /// A scan of the timeline: its photo (opens the viewer), the verdict and "3 days ago -
  /// 87% confidence". The card opens the result.
  private func timelineRow(_ scan: Scan, all: [Scan]) -> some View {
    let result = scan.result
    let name =
      (s.russian ? result.disease_name_ru : result.disease_name) ?? result.disease_name
      ?? result.class_name ?? ""
    let percent = Int(((result.confidence ?? 0) * 100).rounded())
    return HStack(spacing: Space.md) {
      Button {
        let files = all.reversed().map(\.filename)
        open(files, files.firstIndex(of: scan.filename) ?? 0)
      } label: {
        GardenThumb(file: scan.filename, size: 72, corner: 16)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(s.r("result_photo_open_cd")))
      Button {
        s.selected = scan
      } label: {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(name).appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
            .lineLimit(2)
          Text(s.r("timeline_scan_meta", s.relativeDay(scan.date), percent))
            .appFont(.caption).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(14)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
  }

  /// A journal entry: its icon in a circle, the type, the date in `primary` and the text.
  /// A long press edits or deletes it.
  private func journalRow(_ entry: PlantJournalEntry) -> some View {
    HStack(alignment: .top, spacing: Space.md) {
      IconBadge(icon: Self.icon(entry.kind), size: 46, iconSize: 24)
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(entryTitle(entry.kind)).appFont(size: 15, weight: .medium)
          .foregroundStyle(ink)
        Text(s.relativeDay(entry.date)).appFont(.caption).foregroundStyle(leaf)
        if let text = entry.text, !text.isEmpty {
          Text(text).appFont(.body).foregroundStyle(ink).padding(.top, Space.xxs)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(14)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
    .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    .accessibilityElement(children: .combine)
    .contextMenu {
      Button {
        editing = entry
      } label: {
        Text(s.r("edit_entry"))
      }
      Button(role: .destructive) {
        deleting = entry
      } label: {
        Text(s.r("delete_entry"))
      }
    }
  }

  /// DetailJournalController's icon of each entry type.
  static func icon(_ kind: PlantJournalKind) -> String {
    switch kind {
    case .note: return "ic_care"
    case .photo: return "ic_gallery"
    case .watering: return "ic_watering"
    case .fertilising: return "ic_treatment"
    case .repotting: return "ic_garden"
    case .pruning: return "ic_note_pencil"
    case .misting: return "ic_warning"
    }
  }

  private func entryTitle(_ kind: PlantJournalKind) -> String {
    switch kind {
    case .note: return s.r("note_entry")
    case .photo: return s.r("photo_entry")
    case .watering: return s.r("watering_entry")
    case .fertilising: return s.r("fertilising_entry")
    case .repotting: return s.r("repotting_entry")
    case .pruning: return s.r("pruning_entry")
    case .misting: return s.r("misting_entry")
    }
  }
}

/// The Gallery tab: every photo of the plant in three columns, oldest first. A tap opens the
/// viewer; a long press picks a second photo to compare with.
struct PlantGallery: View {
  @EnvironmentObject var s: Store
  let plantID: UUID
  @Binding var message: String?
  var open: ([String], Int) -> Void
  var compare: (String, String) -> Void
  @State private var first: String?

  var body: some View {
    let files = s.garden.galleryPhotos(of: plantID)
    Group {
      if files.isEmpty {
        EmptyState(
          illustration: "illustration_empty_reminders", title: s.r("plant_photos_empty_title"),
          text: s.r("plant_photos_empty_hint"))
      } else {
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6
        ) {
          ForEach(Array(files.enumerated()), id: \.element) { index, file in
            tile(file, index: index, files: files)
          }
        }
      }
    }
    .confirmationDialog(
      s.r("photo_compare_pick_title"),
      isPresented: Binding(get: { first != nil }, set: { if !$0 { first = nil } }),
      titleVisibility: .visible
    ) {
      let candidates = files.filter { $0 != first }
      ForEach(Array(candidates.enumerated()), id: \.element) { index, other in
        Button(s.r("photo_compare_pick_item", index + 1)) {
          if let first { compare(first, other) }
          first = nil
        }
      }
      Button(s.r("cancel"), role: .cancel) { first = nil }
    }
  }

  private func tile(_ file: String, index: Int, files: [String]) -> some View {
    Color.clear
      .aspectRatio(1, contentMode: .fit)
      .overlay { GardenThumb(file: file, size: 120, corner: 0).scaledToFill() }
      .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
      .onTapGesture { open(files, index) }
      .onLongPressGesture { pick(file, files: files) }
      .accessibilityElement()
      .accessibilityLabel(Text(s.r("photo_compare_pick_item", index + 1)))
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { open(files, index) }
      .accessibilityAction(named: Text(s.r("photo_compare_pick_title"))) { pick(file, files: files) }
  }

  private func pick(_ file: String, files: [String]) {
    if files.count < 2 {
      message = s.r("photo_compare_need_two")
    } else {
      first = file
    }
  }
}
