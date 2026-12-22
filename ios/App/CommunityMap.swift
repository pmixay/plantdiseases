import CoreLocation
import MapKit
import Network
import SwiftUI

// The community scans map (Android's `CommunityMapActivity`, `activity_community_map`).
// Zoomed out it paints the k-anonymous density heat (`/community/heatmap`); zoomed in one
// pin per scan (`/community/map`), grouped where pins would overlap. A tap on a scan opens
// its photo, a tap on a group lists its scans. The map is members-only: opening it asks to
// join, declining closes it. Positions are the server's, rounded to about 1 km; the
// person's own position is asked only for "Near me" and rounded the same way.

// MARK: approximate location

/// Asks for the phone's position only when a person taps a location feature, rounds it to
/// about 1 km (two decimals, as Android's `RegionResolver`) and keeps nothing: every answer
/// is used once and dropped.
final class CoarseLocator: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var waiting = [CheckedContinuation<CLLocation?, Never>]()
  var authorizationChanged: (() -> Void)?

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyReduced
  }

  var access: CommunityLocationAccess {
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: return .allowed
    case .notDetermined: return .undecided
    case .restricted: return .restricted
    // Core Location also reports denied when Location Services are off globally.
    default: return .denied
    }
  }

  func requestAccess() {
    if access == .undecided { manager.requestWhenInUseAuthorization() }
  }

  /// Nil when the person declines, location is off or the fix fails.
  @MainActor
  func locate(lookupPlace: Bool = true) async -> CoarseLocation? {
    guard let place = await current() else { return nil }
    var area = CoarseLocation(lat: place.coordinate.latitude, lon: place.coordinate.longitude)
    if lookupPlace {
      let rounded = CLLocation(latitude: area.lat, longitude: area.lon)
      if let mark = try? await CLGeocoder().reverseGeocodeLocation(rounded).first {
        area.country = mark.isoCountryCode.flatMap(CoarseLocation.cleanCountry)
        area.city = mark.locality.flatMap(CoarseLocation.cleanCity)
      }
    }
    return area
  }

  @MainActor
  private func current() async -> CLLocation? {
    guard access == .allowed else { return nil }
    return await withCheckedContinuation { continuation in
      waiting.append(continuation)
      if waiting.count == 1 { manager.requestLocation() }
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorizationChanged?()
    if access != .allowed { finish(nil) }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    finish(locations.last)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    finish(nil)
  }

  private func finish(_ location: CLLocation?) {
    let pending = waiting
    waiting.removeAll()
    for continuation in pending { continuation.resume(returning: location) }
  }
}

// MARK: connection

/// Whether the phone has a network path, for the screens that need the server (Android's
/// `ConnectivityObserver`): the offline strip, and no request while offline.
@MainActor
final class CommunityMapNetwork: ObservableObject {
  static let shared = CommunityMapNetwork()
  @Published private(set) var online = true
  private let monitor = NWPathMonitor()

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      let up = path.status == .satisfied
      Task { @MainActor in self?.online = up }
    }
    monitor.start(queue: DispatchQueue(label: "community.network"))
  }
}

// MARK: map

/// What the map shows for the visible area: heat cells far out, scans close in.
struct MapQuery: Equatable {
  var lat: Double
  var lon: Double
  var latDelta: Double
  var lonDelta: Double

  init(_ region: MKCoordinateRegion) {
    lat = region.center.latitude
    lon = region.center.longitude
    latDelta = region.span.latitudeDelta
    lonDelta = region.span.longitudeDelta
  }

  var box: GeoBox { GeoBox(centerLat: lat, centerLon: lon, latDelta: latDelta, lonDelta: lonDelta) }
  var markers: Bool { MapClusters.showsMarkers(lonDelta: lonDelta) }
}

struct ScanCluster: Identifiable {
  let id: String
  let items: [CommunityScanItem]
  let coordinate: CLLocationCoordinate2D
}

struct HeatSquare: Identifiable {
  let id: Int
  let corners: [CLLocationCoordinate2D]
  let heat: Double
}

/// The hint over the map (`tv_map_hint`).
enum CommunityMapHint {
  case zoomIn, truncated, empty
}

@MainActor
final class CommunityMapModel: ObservableObject {
  @Published private(set) var scans = [CommunityScanItem]()
  @Published private(set) var heat: CommunityHeatmap?
  @Published private(set) var markers = false
  @Published private(set) var loading = false
  @Published private(set) var hint: CommunityMapHint?
  @Published private(set) var failure: ForumRefusal?
  private var generation = 0

  func load(_ query: MapQuery) async {
    generation += 1
    let mine = generation
    loading = true
    defer { if mine == generation { loading = false } }
    failure = nil
    do {
      if query.markers {
        let page: CommunityScans = try await API.fetch(CommunityAPI.map(query.box))
        guard mine == generation, !Task.isCancelled else { return }
        scans = page.items
        heat = nil
        markers = true
        hint = page.truncated == true ? .truncated : (scans.isEmpty ? .empty : nil)
      } else {
        let grid: CommunityHeatmap = try await API.fetch(CommunityAPI.heatmap(query.box))
        guard mine == generation, !Task.isCancelled else { return }
        heat = grid
        scans = []
        markers = false
        hint = grid.cells.isEmpty ? .empty : .zoomIn
      }
    } catch {
      guard mine == generation, !Task.isCancelled else { return }
      scans = []
      heat = nil
      hint = nil
      failure = ForumRefusal(error)
    }
  }

  func clusters(_ query: MapQuery, size: CGSize) -> [ScanCluster] {
    let groups = MapClusters.group(
      scans, latDelta: query.latDelta, lonDelta: query.lonDelta,
      width: Double(size.width), height: Double(size.height))
    return groups.compactMap { group -> ScanCluster? in
      guard let first = group.first, let center = MapClusters.center(group) else { return nil }
      return ScanCluster(
        id: first.id + ".\(group.count)", items: group,
        coordinate: CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon))
    }
  }

  var squares: [HeatSquare] {
    guard let heat else { return [] }
    let size = heat.cell_size_deg ?? 0
    return heat.cells.enumerated().map { index, cell in
      // The server sends each cell's south-west corner.
      let corners = [
        CLLocationCoordinate2D(latitude: cell.lat, longitude: cell.lon),
        CLLocationCoordinate2D(latitude: cell.lat, longitude: cell.lon + size),
        CLLocationCoordinate2D(latitude: cell.lat + size, longitude: cell.lon + size),
        CLLocationCoordinate2D(latitude: cell.lat + size, longitude: cell.lon),
      ]
      return HeatSquare(id: index, corners: corners, heat: MapClusters.heat(cell, max: heat.max_count))
    }
  }
}

/// The scans people shared, on a map: a heat layer far out, photos close in.
struct CommunityMapView: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var membership = ShareMembership.shared
  @State private var rules = false
  @State private var leaving = false
  @State private var note: String?
  @State private var revision = 0

  var body: some View {
    Group {
      if membership.isMember {
        MemberMap(revision: revision)
      } else {
        ScrollView {
          ShareJoinDialog { dismiss() }.padding(Space.gutter)
        }
      }
    }
    .pageTitle(s.r("community_map_title"))
    .onAppear { membership.refresh() }
    .toolbar { toolbar }
    .modifier(
      ShareSafetyDialogs(rules: $rules, leaving: $leaving, note: $note) {
        if !membership.sharing { dismiss() } else { revision += 1 }
      }
    )
    .snackbar($note)
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button {
        rules = true
      } label: {
        Icon("ic_shield_check").foregroundStyle(tone("toolbar_title"))
      }
      .accessibilityLabel(Text(s.r("community_rules_action")))
      .accessibilityIdentifier("mapRules")
    }
    if membership.sharing {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button(s.r("nearby_action_disable")) { leaving = true }
        } label: {
          Image(systemName: "ellipsis").foregroundStyle(tone("toolbar_title"))
        }
        .accessibilityLabel(Text(s.r("nearby_action_disable")))
        .accessibilityIdentifier("mapMenu")
      }
    }
  }
}

private struct MemberMap: View {
  let revision: Int
  @EnvironmentObject var s: Store
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @StateObject private var model = CommunityMapModel()
  @ObservedObject private var membership = ShareMembership.shared
  @ObservedObject private var network = CommunityMapNetwork.shared
  @State private var centeredRequest: Int?
  /// Load even if the first camera callback waits for a gesture and the fix fails.
  private static let initial = MKCoordinateRegion(
    center: CLLocationCoordinate2D(latitude: 20, longitude: 0),
    span: MKCoordinateSpan(latitudeDelta: 40, longitudeDelta: 36))
  @State private var position = MapCameraPosition.region(MemberMap.initial)
  @State private var query: MapQuery? = MapQuery(MemberMap.initial)
  @State private var group: CommunityMapGroup?
  @State private var photo: ShareSimilarPhoto?
  @State private var size = CGSize.zero
  @State private var retry = 0
  @State private var centerRequest = 0
  @State private var note: String?

  var body: some View {
    GeometryReader { proxy in
      map
        .onAppear { size = proxy.size }
        .onChange(of: proxy.size) { _, new in size = new }
    }
    .overlay(alignment: .top) {
      if !network.online {
        OfflineNotice()
      } else if let failure = model.failure {
        ErrorNotice(text: s.forumError(failure)) { retry += 1 }
          .padding(Space.sm)
      }
    }
    .overlay(alignment: .top) { hint }
    .overlay(alignment: .topTrailing) { progress }
    .floatingButton(
      icon: "ic_my_location", accessibilityLabel: s.r("community_map_near_me"),
      identifier: "mapNearMe"
    ) {
      centerRequest += 1
    }
    .task(id: centerRequest) { await center() }
    .task(id: MapLoad(query: query, online: network.online, retry: retry, revision: revision)) {
      guard let query, network.online, !s.demo else { return }
      try? await Task.sleep(nanoseconds: 400_000_000)
      guard !Task.isCancelled, membership.isMember else { return }
      await model.load(query)
    }
    .sheet(item: $group) { group in
      CommunityMapGroupSheet(items: group.items)
    }
    .fullScreenCover(item: $photo) { item in
      CommunityPhotoViewer(urls: [item.url], start: 0)
    }
    .snackbar($note)
  }

  private struct MapLoad: Equatable {
    let query: MapQuery?
    let online: Bool
    let retry: Int
    let revision: Int
  }

  private var map: some View {
    let current = query
    return Map(position: $position) {
      if let current, model.markers {
        ForEach(model.clusters(current, size: size)) { cluster in
          Annotation("", coordinate: cluster.coordinate, anchor: .center) {
            Button {
              tap(cluster.items)
            } label: {
              CommunityMapPin(items: cluster.items)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(s.r("community_map_group_title", cluster.items.count)))
          }
        }
      } else {
        ForEach(model.squares) { square in
          MapPolygon(coordinates: square.corners)
            .foregroundStyle(heatColor(square.heat))
        }
      }
    }
    .mapStyle(.standard(pointsOfInterest: .excludingAll))
    .onMapCameraChange(frequency: .onEnd) { context in
      query = MapQuery(context.region)
    }
  }

  /// Android's `heatColor`: green when sparse, through amber, to red when dense, the
  /// alpha rising with density.
  private func heatColor(_ heat: Double) -> Color {
    let t = min(1, max(0, heat))
    return Color(red: t, green: 200 * (1 - t) / 255, blue: 40.0 / 255)
      .opacity((90 + 120 * t) / 255)
  }

  /// `tv_map_hint` on `bg_species_chip`: a chip over the map, so a glass capsule.
  @ViewBuilder private var hint: some View {
    if let text = hintText, !model.loading, network.online, model.failure == nil {
      Text(text)
        .appFont(.bodySmall).foregroundStyle(ink)
        .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
        .glassCapsule()
        .padding(.top, Space.md)
        .accessibilityIdentifier("mapHint")
    }
  }

  private var hintText: String? {
    switch model.hint {
    case .zoomIn: return s.r("community_map_zoom_in")
    case .truncated: return s.r("community_map_truncated")
    case .empty: return s.r("community_map_empty")
    case nil: return nil
    }
  }

  @ViewBuilder private var progress: some View {
    if model.loading {
      ProgressView().tint(tone("primary"))
        .frame(width: 36, height: 36)
        .padding(Space.md)
    }
  }

  /// A lone scan opens its photo; a group lists its scans.
  private func tap(_ items: [CommunityScanItem]) {
    if items.count == 1 {
      guard let url = CommunityAPI.thumbURL(items[0].thumb_path) else {
        note = s.r("forum_scan_unavailable")
        return
      }
      photo = ShareSimilarPhoto(url: url)
    } else {
      group = CommunityMapGroup(items: items)
    }
  }

  /// A failed fix leaves a usable world map. No geocoder is needed to centre it.
  private func center() async {
    guard !s.demo, membership.isMember else { return }
    guard centeredRequest != centerRequest else { return }
    let here = await membership.locate(lookupPlace: false)
    guard !Task.isCancelled else { return }
    centeredRequest = centerRequest
    guard let here else {
      membership.refresh()
      note = s.t("Location unavailable. Move the map or try Near me again.",
        "Местоположение недоступно. Переместите карту или нажмите «Рядом со мной» ещё раз.")
      return
    }
    withAnimation(reduceMotion ? nil : .default) {
      position = .region(
        MKCoordinateRegion(
          center: CLLocationCoordinate2D(latitude: here.lat, longitude: here.lon),
          span: MKCoordinateSpan(latitudeDelta: 0.25, longitudeDelta: 0.3)))
    }
  }
}

struct CommunityMapGroup: Identifiable {
  let items: [CommunityScanItem]
  var id: String { items.map(\.id).joined(separator: "|") }
}

/// A map pin, 40 across: a lone scan is its photo in a white ring (the disease icon in
/// `disease_red` until the photo loads); a group is its count in white on `primary`.
struct CommunityMapPin: View {
  let items: [CommunityScanItem]

  var body: some View {
    if items.count > 1 {
      ZStack {
        Circle().fill(tone("primary"))
        Circle().strokeBorder(Color.white, lineWidth: 2)
        Text(items.count > 99 ? "99+" : "\(items.count)")
          .font(.system(size: items.count > 99 ? 12 : 15, weight: .bold))
          .foregroundStyle(Color.white)
      }
      .frame(width: 40, height: 40)
      .accessibilityElement()
      .accessibilityLabel(Text("\(items.count)"))
    } else {
      single.frame(width: 40, height: 40)
    }
  }

  @ViewBuilder private var single: some View {
    if let url = CommunityAPI.thumbURL(items.first?.thumb_path) {
      AsyncImage(url: url) { phase in
        if let image = phase.image {
          image.resizable().scaledToFill()
            .frame(width: 36, height: 36)
            .clipShape(Circle())
            .padding(2)
            .background(Circle().fill(Color.white))
        } else {
          diseaseIcon
        }
      }
    } else {
      diseaseIcon
    }
  }

  private var diseaseIcon: some View {
    CommunityMapDiseaseIcon(disease: items.first?.disease)
      .foregroundStyle(tone("disease_red"))
  }
}

/// The guide icon of a diagnosis (`DiseaseCatalog.guideItemForClass`), tinted by the caller;
/// `ic_plant_placeholder` for a diagnosis the guide has no page for.
struct CommunityMapDiseaseIcon: View {
  let disease: String?

  var body: some View {
    switch disease {
    case "powdery_mildew": Icon("ic_disease_powdery_mildew", size: 40, tinted: true)
    case "leaf_spot": Icon("ic_disease_leaf_spot", size: 40, tinted: true)
    case "gray_mold_botrytis": Icon("ic_disease_botrytis", size: 40, tinted: true)
    case "viral_disease": Icon("ic_disease_viral", size: 40, tinted: true)
    case "pests", "mealybugs", "mealybug", "scale", "scale_insects": Icon("ic_pest", size: 40)
    default: Icon("ic_plant_placeholder", size: 40)
    }
  }
}

/// The scans behind one pin (Android's bottom sheet: the `Title` "N scans here" and the
/// `item_nearby_scan` rows). A row's photo opens full screen.
struct CommunityMapGroupSheet: View {
  @EnvironmentObject var s: Store
  let items: [CommunityScanItem]
  @State private var photo: ShareSimilarPhoto?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("community_map_group_title", items.count))
          .appFont(.title).foregroundStyle(ink)
          .padding(.leading, Space.xl2).padding(.trailing, Space.md)
          .padding(.vertical, Space.xl2)
          .accessibilityAddTraits(.isHeader)
        LazyVStack(spacing: 0) {
          ForEach(items) { item in
            NearbyScanRow(item: item) {
              if let url = CommunityAPI.thumbURL(item.thumb_path) {
                photo = ShareSimilarPhoto(url: url)
              }
            }
          }
        }
        .padding(.bottom, Space.md)
      }
    }
    .background(tone("background").ignoresSafeArea())
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .fullScreenCover(item: $photo) { item in
      CommunityPhotoViewer(urls: [item.url], start: 0)
    }
  }
}

/// One shared scan (`item_nearby_scan`): the diagnosis, the place, the distance and time,
/// the views at the end, then the photo full width, 260 high. Never an author.
struct NearbyScanRow: View {
  @EnvironmentObject var s: Store
  let item: CommunityScanItem
  let open: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: Space.sm) {
        VStack(alignment: .leading, spacing: 0) {
          Text(s.t(ForumLabels.condition(item.disease)))
            .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink).lineLimit(1)
          let place = ForumLabels.place(item, ru: s.russian)
          if !place.isEmpty {
            Text(place).appFont(.caption).foregroundStyle(ink).lineLimit(1)
          }
          if !when.isEmpty {
            Text(when).appFont(.caption).foregroundStyle(ink).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Space.xs) {
          Icon("ic_eye", size: 18).foregroundStyle(mutedInk)
          Text("\(item.view_count ?? 0)").appFont(.bodySmall).foregroundStyle(ink)
        }
        .accessibilityElement(children: .combine)
      }
      Button(action: open) {
        ShareScanPhoto(url: CommunityAPI.thumbURL(item.thumb_path))
          .frame(maxWidth: .infinity)
          .frame(height: 260)
          .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
      }
      .buttonStyle(.plain)
      .disabled(CommunityAPI.thumbURL(item.thumb_path) == nil)
      .accessibilityLabel(Text(s.t(ForumLabels.condition(item.disease))))
      .padding(.top, Space.sm)
      Rectangle().fill(tone("surface_variant")).frame(height: 1)
        .padding(.top, Space.md)
        .accessibilityHidden(true)
    }
    .padding(Space.md)
  }

  /// "≈ 3 km, 2 hr. ago": the distance (nearby scope only) and the time.
  private var when: String {
    var parts = [String]()
    if let km = ShareSimilar.kilometres(item.distance_km) {
      parts.append(s.r("community_distance_near", km))
    }
    let age = s.ago(item.created_at)
    if !age.isEmpty { parts.append(age) }
    return parts.joined(separator: ", ")
  }
}
