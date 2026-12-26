import SwiftUI

/// Android's "Add to garden" (`GardenAttachController`): a list of the garden's plants to
/// attach the scan to, and "Create new plant". With no plants it opens the create sheet at
/// once. Either way the result stays open, says "Scan added to garden" and its button turns
/// to "In garden".
struct ResultGardenSheet: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  let scan: Scan
  /// Links a live scan, which the garden file does not hold. False when that failed.
  var link: ((UUID) async -> Bool)? = nil
  let added: (String) -> Void
  @State private var creating = false

  var body: some View {
    Group {
      if creating || s.garden.plants.isEmpty {
        ResultCreatePlant(scan: scan, link: link) {
          added(s.r("scan_added_to_garden"))
          dismiss()
        } cancel: {
          dismiss()
        }
      } else {
        SheetScaffold(s.r("add_to_garden"), close: { dismiss() }) {
          Text(s.r("add_to_garden_hint")).appFont(.bodySmall).foregroundStyle(ink)
          VStack(spacing: 0) {
            ForEach(s.garden.plants) { plant in
              Button {
                attach(plant.id)
              } label: {
                SectionRow(icon: "ic_garden", title: plant.name, chevron: true)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("attach." + plant.name)
            }
          }
        } buttons: {
          AdaptiveRow {
            Button(s.r("cancel")) { dismiss() }.appButton(.outlined, fullWidth: true)
            Button {
              creating = true
            } label: {
              Text(s.r("create_new_plant"))
            }
            .appButton(.filled, fullWidth: true)
            .accessibilityIdentifier("newPlant")
          }
        }
        .presentationDetents([.medium, .large])
      }
    }
  }

  private func attach(_ id: UUID) {
    if let link {
      Task {
        if await link(id) { added(s.r("scan_added_to_garden")) }
        dismiss()
      }
      return
    }
    if s.update({ g in
      if let i = g.scans.firstIndex(where: { $0.id == scan.id }) { g.scans[i].plantID = id }
    }) {
      added(s.r("scan_added_to_garden"))
      dismiss()
    }
  }
}

/// Android's `CreatePlantSheet` (`sheet_create_plant.xml`): a name (suggested from the
/// species or the verdict), the species with "Suggest species" from the scan photo, a room,
/// Cancel and Save.
struct ResultCreatePlant: View {
  @EnvironmentObject var s: Store
  let scan: Scan
  /// Links a live scan. Its species was looked up with the scan, so there is no second lookup.
  var link: ((UUID) async -> Bool)? = nil
  let saved: () -> Void
  let cancel: () -> Void
  @State private var name = ""
  @State private var species = ""
  @State private var scientific: String?
  @State private var room = ""
  @State private var nameError: String?
  @State private var status: String?
  @State private var candidates: [SpeciesIdentification.Match] = []
  @State private var identifying = false
  @State private var prefilled = false
  @State private var started = false

  var body: some View {
    SheetScaffold(s.r("create_new_plant"), close: cancel) {
      HStack(alignment: .top, spacing: Space.md) {
        IconBadge(icon: "ic_garden", size: 48)
        Text(s.r("plant_dialog_add_subtitle")).appFont(.bodySmall).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      OutlinedField(
        label: s.r("plant_name"), text: $name, error: nameError, identifier: "plantName")
      OutlinedField(label: s.r("plant_species"), text: $species, identifier: "plantSpecies")
      speciesSuggest
      roomPicker
    } buttons: {
      AdaptiveRow {
        Button(s.r("cancel"), action: cancel).appButton(.outlined, fullWidth: true)
        Button(action: save) {
          ButtonLabel(s.r("save"), icon: "ic_healthy")
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("savePlant")
      }
    }
    .presentationDetents([.large])
    .onAppear(perform: prefill)
  }

  @ViewBuilder private var speciesSuggest: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !prefilled && candidates.isEmpty && link == nil {
        Button(action: identify) {
          ButtonLabel(s.r("species_suggest_button"), icon: "ic_scan")
        }
        .appButton(.tonal)
        .disabled(identifying || s.demo)
        .accessibilityIdentifier("suggestSpecies")
      }
      if let status, !status.isEmpty {
        Text(status).appFont(.bodySmall).foregroundStyle(ink)
      }
      ForEach(candidates.prefix(3)) { match in
        Button {
          pick(match)
        } label: {
          HStack(spacing: Space.md) {
            VStack(alignment: .leading, spacing: 0) {
              Text(match.common_names?.first ?? match.scientific_name ?? s.r("species_suggest_unknown_name"))
                .appFont(.bodyMedium).foregroundStyle(ink).lineLimit(1)
              if let latin = match.scientific_name, latin != (match.common_names?.first ?? "") {
                Text(latin).appFont(.caption).italic().foregroundStyle(ink).lineLimit(1)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(s.r("species_suggest_match", match.percent)).appFont(.caption)
              .foregroundStyle(tone("primary"))
          }
          .padding(Space.md)
          .background(
            tone("surface_container_low"),
            in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
              .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
  }

  private var roomPicker: some View {
    let names = RoomPresets.choices(existing: s.garden.plants.map(\.room), russian: s.russian)
    return VStack(alignment: .leading, spacing: Space.xs) {
      Text(s.r("plant_room")).appFont(.caption).foregroundStyle(ink)
      Menu {
        Button(s.r("plant_room_unassigned")) { room = "" }
        ForEach(names, id: \.self) { item in
          Button(item) { room = item }
        }
      } label: {
        HStack {
          Text(room.isEmpty ? s.r("plant_room_unassigned") : room).appFont(.body)
            .foregroundStyle(ink)
          Spacer()
          Icon("ic_chevron_down", size: 18).foregroundStyle(mutedInk)
        }
        .padding(.horizontal, Space.lg).frame(minHeight: 56)
        .overlay(
          RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
        )
        .contentShape(Rectangle())
      }
      .accessibilityLabel(Text(s.r("plant_room")))
    }
  }

  private func prefill() {
    guard !started else { return }
    started = true
    name = ResultVerdict.suggestedPlantName(scan.result, russian: s.russian)
    let best = scan.result.species?.best
    let common = best?.common_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let latin = ResultState.speciesName(scan.result)
    if latin != nil || !common.isEmpty {
      species = common.isEmpty ? (latin ?? "") : common
      scientific = latin
      prefilled = true
      if let percent = ResultVerdict.speciesPercent(scan.result) {
        status = s.r("species_suggest_prefilled", percent)
      }
    }
  }

  private func identify() {
    guard !s.demo, !identifying else { return }
    guard let jpeg = try? Data(contentsOf: s.photo(scan)) else {
      status = s.r("species_suggest_unavailable_body")
      return
    }
    identifying = true
    status = s.r("species_suggest_loading")
    candidates = []
    Task {
      defer { identifying = false }
      do {
        let reply: SpeciesIdentification = try await API.fetch(
          ScanRequests.identify(jpeg, locale: s.locale))
        switch reply.outcome {
        case .matches(let list):
          status = s.r("species_suggest_title")
          candidates = Array(list.prefix(3))
        case .none, .notAPlant:
          status = s.r("species_suggest_no_results")
        case .unavailable, .quota:
          status = unavailable(reply.source)
        }
      } catch {
        if case APIError.quota = error {
          s.report(error)
        }
        status = s.r("species_suggest_unavailable_body")
      }
    }
  }

  private func unavailable(_ source: String?) -> String {
    switch source {
    case "rate_limited": return s.r("species_suggest_unavailable_rate_limited")
    case "budget_exhausted": return s.r("species_suggest_unavailable_budget_exhausted")
    default: return s.r("species_suggest_unavailable_body")
    }
  }

  private func pick(_ match: SpeciesIdentification.Match) {
    let display = match.common_names?.first ?? match.scientific_name ?? s.r("species_suggest_unknown_name")
    let suggested = ResultVerdict.suggestedPlantName(scan.result, russian: s.russian)
    species = display
    scientific = match.scientific_name
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name == suggested {
      name = display
    }
    candidates = []
    prefilled = true
    status = nil
  }

  private func save() {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else {
      nameError = s.r("plant_name_required")
      return
    }
    nameError = nil
    var plant = Plant(name: clean)
    plant.species = species.trimmingCharacters(in: .whitespacesAndNewlines)
    plant.room = room
    plant.scientificName = scientific
    plant.created = Date()
    let id = plant.id
    if s.update({ g in
      g.plants.append(plant)
      if let i = g.scans.firstIndex(where: { $0.id == scan.id }) { g.scans[i].plantID = id }
    }) {
      s.scheduleCare(id)
      guard let link else { return saved() }
      Task {
        if await link(id) { saved() } else { cancel() }
      }
    }
  }
}
