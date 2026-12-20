import SwiftUI

/// The Garden tab (GardenFragment, fragment_garden.xml): the plain header with the search
/// action, the care calendar and "Add room" pair, the "Do today" card while something is
/// open today, the search field when it is open, the room cards with the unassigned bucket
/// last, the empty state of a garden with nothing in it, and the "Add plant" button floating
/// above. A plant added here opens in the room its form chose.
struct GardenView: View {
  @EnvironmentObject var s: Store
  @State private var searching = false
  @State private var query = ""
  @State private var adding = false
  @State private var addingRoom = false
  @State private var renaming: String?
  @State private var deleting: String?
  /// The plant the add sheet created, opened once the sheet is gone.
  @State private var created: GardenOpening?
  @State private var opened: GardenOpening?

  /// Rooms or plants: the empty state shows only for a garden with neither.
  var hasContent: Bool { !s.garden.plants.isEmpty || !s.garden.roomNames.isEmpty }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        PageHeader(s.r("garden_title")) {
          HeaderIconButton(icon: "ic_search", label: s.r("garden_search_hint")) {
            withAnimation(.easeInOut(duration: 0.1)) {
              searching.toggle()
              if !searching { query = "" }
            }
          }
          .accessibilityIdentifier("gardenSearchToggle")
        }
        VStack(alignment: .leading, spacing: 0) {
          if hasContent {
            actions.padding(.top, Space.lg)
          }
          doToday
          if searching {
            SearchField(text: $query, prompt: s.r("garden_search_hint"), identifier: "gardenSearch")
              .padding(.top, Space.md)
          }
          if hasContent {
            rooms.padding(.top, Space.lg)
          } else {
            empty.padding(.top, Space.xl2)
          }
        }
        .padding(.horizontal, Space.gutter)
      }
      .padding(.bottom, 96)
    }
    .tabPage()
    .overlay(alignment: .bottomTrailing) {
      if hasContent {
        FloatingButton(icon: "ic_garden", label: s.r("add_plant"), identifier: "addPlant") {
          adding = true
        }
        .padding(.trailing, Space.lg).padding(.bottom, Space.xl)
      }
    }
    .sheet(isPresented: $adding, onDismiss: openCreated) {
      NavigationStack {
        PlantEditor(plant: Plant(name: ""), sheet: true) { plant in
          created = GardenOpening(plant, garden: s.garden)
        }
      }
    }
    .sheet(isPresented: $addingRoom) { RoomNameSheet(existing: nil) }
    .sheet(item: renamingItem) { item in RoomNameSheet(existing: item.name) }
    .modifier(RoomDeleteConfirm(room: $deleting))
    .navigationDestination(item: $opened) { next in
      RoomDetailView(room: next.room, opening: next.plantID)
    }
  }

  /// openCreatedPlant: the new plant's room, with the plant's page on top.
  private func openCreated() {
    guard let next = created else { return }
    created = nil
    opened = next
  }

  var renamingItem: Binding<GardenRoomName?> {
    Binding(
      get: { renaming.map { GardenRoomName(name: $0) } },
      set: { renaming = $0?.name })
  }

  /// The "Do today" card, only while today has open tasks.
  @ViewBuilder var doToday: some View {
    let now = Date()
    let today = CareDay(s.garden, date: now, russian: s.russian)
    if today.openCount > 0 {
      GardenDoTodayCard(today: today, now: now).padding(.top, Space.lg)
    }
  }

  /// The care calendar and "Add room", paired at a fixed place under the header.
  var actions: some View {
    HStack(spacing: Space.sm) {
      NavigationLink {
        CalendarView()
      } label: {
        ButtonLabel(s.r("garden_care_calendar"), icon: "ic_calendar")
      }
      .appButton(.outlined, fullWidth: true)
      .accessibilityIdentifier("calendar")
      Button {
        addingRoom = true
      } label: {
        ButtonLabel(s.r("room_add"), icon: "ic_add")
      }
      .appButton(.outlined, fullWidth: true)
      .accessibilityIdentifier("addRoom")
    }
  }

  @ViewBuilder var rooms: some View {
    let cards = s.garden.roomCards(matching: searching ? query : "")
    let needle = searching ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    if cards.isEmpty && !needle.isEmpty {
      Text(s.r("garden_search_empty", needle)).appFont(.body).foregroundStyle(ink)
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .padding(.horizontal, Space.sm).padding(.vertical, Space.xl2)
    } else {
      VStack(alignment: .leading, spacing: Space.md) {
        if s.garden.roomNames.isEmpty && needle.isEmpty {
          // Plants but no rooms yet: a nudge, not an error.
          Text(s.r("room_why_hint")).appFont(.bodySmall).foregroundStyle(ink)
            .padding(.horizontal, Space.xs)
        }
        ForEach(cards) { card in roomCard(card) }
      }
    }
  }

  func roomCard(_ card: GardenRoomSummary) -> some View {
    NavigationLink {
      RoomDetailView(room: card.name)
    } label: {
      GardenRoomCard(room: card)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(card.name.map { "room." + $0 } ?? "room.unassigned")
    .contextMenu {
      if let name = card.name {
        Button(s.r("room_rename")) { renaming = name }
        Button(s.r("room_delete"), role: .destructive) { deleting = name }
      }
    }
  }

  /// garden_empty_state: the picture, the title and hint, "Add your first plant" and the
  /// "Add room" text button.
  var empty: some View {
    EmptyState(
      illustration: "illustration_empty_garden", title: s.r("empty_garden_title"),
      text: s.r("empty_garden_hint"), action: s.r("empty_garden_cta_add"), actionIcon: "ic_garden",
      actionIdentifier: "addPlant", run: { adding = true }, secondary: s.r("room_add"),
      secondaryIcon: "ic_add", runSecondary: { addingRoom = true })
  }
}

/// A room name as a sheet item.
struct GardenRoomName: Identifiable {
  let name: String
  var id: String { name }
}
