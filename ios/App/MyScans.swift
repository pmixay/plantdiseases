import SwiftUI

/// My scans (`activity_my_scans.xml` over `fragment_gallery.xml`): the All, Healthy and
/// Diseased chips with the clear-history button at the end of their row, then a two-column
/// grid of scan cards. A tap opens the result; a long press asks to delete the scan. This is
/// the only place a person finds and deletes earlier scans.
struct MyScansView: View {
  @EnvironmentObject var s: Store
  @State private var filter: MyScansModel.Filter = .all
  @State private var deleting: HistoryScan?
  @State private var cards = [LeafCard]()
  @State private var opened: LeafRecord?
  @State private var clearing = false
  @State private var message: String?

  init() {}

  private let columns = [
    GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm),
  ]

  var body: some View {
    let all = HistoryScan.list(s.garden.scans, cards, filter: .all)
    let shown = HistoryScan.list(s.garden.scans, cards, filter: filter)
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        filters(hasScans: !all.isEmpty)
        if all.isEmpty {
          EmptyState(
            illustration: "illustration_empty_scans", title: s.r("empty_gallery"),
            text: s.r("empty_gallery_hint"), action: s.r("first_scan_cta"), actionIcon: "ic_scan",
            actionIdentifier: "firstScan", run: { s.tab = 2 }
          )
          .padding(.top, Space.xl3)
        } else if shown.isEmpty {
          VStack(spacing: Space.lg) {
            Icon("ic_plant_placeholder", size: 80).foregroundStyle(tone("primary_variant"))
            Text(s.r("filter_empty_hint"))
              .appFont(.body).foregroundStyle(ink).multilineTextAlignment(.center)
          }
          .padding(.horizontal, Space.xl3).padding(.top, 64)
          .frame(maxWidth: .infinity)
        } else {
          LazyVGrid(columns: columns, spacing: Space.sm) {
            ForEach(shown) { item in
              switch item {
              case .photo(let scan):
                MyScansCard(scan: scan, open: { s.selected = scan }, delete: { deleting = item })
              case .live(let card):
                LeafHistoryCard(card: card, open: { open(card) }, delete: { deleting = item })
              }
            }
          }
          .padding(Space.md)
        }
      }
    }
    .pageTitle(s.r("profile_my_scans"))
    .task { await loadLive() }
    .fullScreenCover(item: $opened, onDismiss: { Task { await loadLive() } }) { record in
      NavigationStack { LeafResultPage(record: record, close: { opened = nil }) }
    }
    .alert(
      s.r("delete_scan"),
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    ) {
      Button(s.r("cancel"), role: .cancel) { deleting = nil }
      Button(s.r("delete"), role: .destructive) {
        if let item = deleting {
          switch item {
          case .photo(let scan): remove([scan])
          case .live(let card): deleteLive(card.id)
          }
        }
        deleting = nil
      }
    } message: {
      Text(s.r("delete_scan_confirm"))
    }
    .alert(s.r("clear_history"), isPresented: $clearing) {
      Button(s.r("cancel"), role: .cancel) {}
      Button(s.r("clear_all"), role: .destructive) {
        remove(s.garden.scans)
        deleteLive(nil)
      }
    } message: {
      Text(s.r("clear_history_confirm"))
    }
    .snackbar($message)
  }

  private func loadLive() async {
    do { cards = try await s.leafArchive.list() }
    catch { message = s.r("live_scan_open_error") }
  }

  private func open(_ card: LeafCard) {
    Task {
      do { opened = try await s.leafArchive.open(card.id) }
      catch { message = s.r("live_scan_open_error") }
    }
  }

  private func deleteLive(_ id: UUID?) {
    Task {
      do {
        if let id { try await s.deleteLive([id]) }
        else {
          try await s.deleteLive(cards.map(\.id))
          try await s.leafArchive.clear()
          if s.garden.scans.isEmpty { message = s.r("history_cleared") }
        }
        await loadLive()
      } catch { message = s.t("Could not delete the live scan", "Не удалось удалить живой скан") }
    }
  }

  private func filters(hasScans: Bool) -> some View {
    HStack(spacing: Space.sm) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          chip(.all, s.r("filter_all"))
          chip(.healthy, s.r("filter_healthy"))
          chip(.diseased, s.r("filter_diseased"))
        }
      }
      if hasScans {
        Button {
          clearing = true
        } label: {
          Icon("ic_delete", size: 24).foregroundStyle(ink).frame(width: 40, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(s.r("clear_history")))
        .accessibilityIdentifier("clearHistory")
      }
    }
    .padding(.leading, Space.gutter).padding(.trailing, Space.sm)
  }

  private func chip(_ value: MyScansModel.Filter, _ text: String) -> some View {
    FilterChip(text, selected: filter == value, check: false) { filter = value }
  }

  /// Removes scans from the garden, and their photos and doctor conversations from the phone.
  private func remove(_ scans: [Scan]) {
    let ids = Set(scans.map(\.id))
    if s.update({ garden in garden.scans.removeAll { ids.contains($0.id) } }) {
      for scan in scans { s.removeFiles(of: scan) }
    }
  }
}

/// One scan card (`item_gallery_scan.xml`): the photo, 160 high, with a 4pt status strip at
/// its foot, the name in the status colour, the confidence and the date.
struct MyScansCard: View {
  @EnvironmentObject var s: Store
  let scan: Scan
  let open: () -> Void
  let delete: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    let status = MyScansModel.status(scan) == .healthy ? tone("healthy_green") : tone("disease_red")
    let name = scan.result.title(s.russian)
    VStack(alignment: .leading, spacing: 0) {
      photo
        .frame(maxWidth: .infinity).frame(height: 160).clipped()
        .overlay(alignment: .bottom) { Rectangle().fill(status).frame(height: 4) }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(name).appFont(.bodyMedium).foregroundStyle(status).lineLimit(1)
        HStack(spacing: Space.xs) {
          Text(MyScansModel.percent(scan).map { s.r("confidence_format", $0) } ?? "")
            .appFont(.bodySmall).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(date).appFont(.caption).foregroundStyle(ink)
        }
      }
      .padding(Space.md)
    }
    .background(tone("surface"), in: shape)
    .clipShape(shape)
    .overlay(shape.strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
    .contentShape(shape)
    .onTapGesture(perform: open)
    .onLongPressGesture(perform: delete)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(named: Text(s.r("delete_scan")), delete)
    .accessibilityIdentifier("scan." + scan.id.uuidString)
  }

  @ViewBuilder private var photo: some View {
    if let image = s.image(scan) {
      Image(uiImage: image).resizable().scaledToFill()
    } else {
      PhotoPlaceholder()
    }
  }

  private var date: String {
    switch MyScansModel.age(scan.date) {
    case .today: return s.r("date_today")
    case .yesterday: return s.r("date_yesterday")
    case .daysAgo(let days): return s.r("date_days_ago", days)
    case .stamp(let text): return text
    }
  }
}

private struct LeafHistoryCard: View {
  @EnvironmentObject var s: Store
  let card: LeafCard
  let open, delete: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.r("live_scan_badge")).appFont(.caption).foregroundStyle(leaf)
      HStack(spacing: Space.xxs) {
        ForEach(card.thumbnails.indices, id: \.self) { i in
          if let image = UIImage(data: card.thumbnails[i]) {
            Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipped()
          }
        }
      }.frame(height: 96).clipShape(RoundedRectangle(cornerRadius: Radius.small))
      Text(s.leafTitle(card.verdict, certain: card.certain)).appFont(.bodyMedium)
      if card.verdict != nil { Text(s.leafShare(card.share, of: card.checked)).appFont(.bodySmall) }
      Text(card.date, style: .date).appFont(.caption)
    }
    .foregroundStyle(ink).card().contentShape(Rectangle())
    .onTapGesture(perform: open).onLongPressGesture(perform: delete)
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    .accessibilityAction(named: Text(s.r("delete_scan")), delete)
    .accessibilityIdentifier("liveHistory")
  }
}
