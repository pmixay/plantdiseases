import UIKit
import SwiftUI

// Community membership and the community block of a result (Android's `CommunityJoin`,
// `CommunityUploader`, `lockNearbyPreview` and `ui/result/CommunityController`).
//
// Membership means location access plus sharing: while a member is signed in, each
// accepted server scan they make is published to the community (photo, diagnosis and
// approximate area), once. The map and the scans near you need it; the join dialog says
// what it shares, and the map's menu leaves. There is no separate sharing switch.

/// Whether this phone is a community member. Sharing on is remembered here; location
/// access is the system's.
@MainActor
final class ShareMembership: ObservableObject {
  static let shared = ShareMembership()

  @Published private(set) var sharing: Bool
  /// The location answer, re-read whenever a screen asks.
  @Published private(set) var access: CommunityLocationAccess = .undecided
  private var requesting = false
  private let demo: Bool
  private let locator = CoarseLocator()
  private static let key = "community.uploads"

  init() {
    #if DEBUG
      demo = ProcessInfo.processInfo.arguments.contains("-UITest")
    #else
      demo = false
    #endif
    sharing = demo ? false : UserDefaults.standard.bool(forKey: Self.key)
    locator.authorizationChanged = { [weak self] in
      Task { @MainActor in self?.refresh() }
    }
    refresh()
  }

  var isMember: Bool { access.isMember(sharing: sharing) }

  func refresh() {
    let current: CommunityLocationAccess = demo ? .denied : locator.access
    if current != .undecided { requesting = false }
    if current != access { access = current }
  }

  func requestAccess() {
    guard !demo, !requesting else { return }
    requesting = true
    locator.requestAccess()
    refresh()
  }

  /// A result can ask for nearby scans and upload at the same time. Share the fix.
  func locate(lookupPlace: Bool = true) async -> CoarseLocation? {
    refresh()
    guard isMember else { return nil }
    let area = await locator.locate(lookupPlace: lookupPlace)
    refresh()
    return isMember ? area : nil
  }

  func join() {
    refresh()
    if access == .allowed { setSharing(true) }
  }

  /// Stops sharing new scans. Scans already shared stay in the community.
  func leave() { setSharing(false) }

  private func setSharing(_ on: Bool) {
    sharing = on
    if !demo { UserDefaults.standard.set(on, forKey: Self.key) }
  }
}

/// Publishes a member's fresh server scan to the community, once and silently, as
/// Android's `CommunityUploader` does right after the analysis. Every step is best-effort:
/// nothing here is ever shown to the person.
@MainActor
final class ShareUploader {
  static let shared = ShareUploader()
  private var attempts: ShareAttempts
  private static let key = "community.shared"

  init() {
    if let data = UserDefaults.standard.data(forKey: Self.key),
      let saved = try? JSONDecoder().decode(ShareAttempts.self, from: data)
    {
      attempts = saved
    } else {
      attempts = ShareAttempts()
    }
  }

  func shareIfMember(_ scan: Scan, photo: URL, signedIn: Bool, locale: String, demo: Bool) async {
    guard !demo, signedIn else { return }
    ShareMembership.shared.refresh()
    guard ShareMembership.shared.isMember,
      ShareAttempts.fresh(scan.date),
      case .ready(let share) = ScanShareCheck.of(scan.result),
      !attempts.tried(share.token)
    else { return }
    // The publication is bound to the exact bytes the server analysed: the saved photo.
    guard let jpeg = try? Data(contentsOf: photo) else { return }
    attempts.record(share.token)
    if let data = try? JSONEncoder().encode(attempts) {
      UserDefaults.standard.set(data, forKey: Self.key)
    }
    let area = await ShareMembership.shared.locate()
    guard ShareMembership.shared.isMember else { return }
    let best = scan.result.species?.best
    let request = CommunityAPI.shareScan(
      share, jpeg: jpeg, location: area, locale: locale,
      species: best?.scientific_name, speciesScore: best?.score.map(Double.init))
    _ = try? await API.send(request)
  }
}

// MARK: join

/// Keep the disclosure on the current page. No alert dismissal, navigation callback
/// or global pending grant can complete a join after this view has gone away.
struct ShareJoinDialog: View {
  @EnvironmentObject private var s: Store
  @Environment(\.scenePhase) private var phase
  @Environment(\.openURL) private var openURL
  @ObservedObject private var membership = ShareMembership.shared
  @State private var state = CommunityJoinState.offer
  @State private var openFailed = false
  let cancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      Text(s.r("community_join_title")).appFont(.title).accessibilityAddTraits(.isHeader)
      Text(s.r("community_join_body")).appFont(.body)
      switch state {
      case .offer:
        Button(s.r("community_join_cta")) {
          membership.refresh()
          state.join(membership.access)
          if state == .waiting { membership.requestAccess() }
          complete()
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("communityJoin")
      case .waiting, .joined:
        ProgressView()
      case .settings, .restricted:
        Text(guidance).appFont(.bodyMedium)
        if openFailed {
          Text(s.t("Open Settings manually.", "Откройте настройки вручную.")).appFont(.body)
        }
        Button(s.t("Open Settings", "Открыть настройки")) {
          guard !s.demo, let url = URL(string: UIApplication.openSettingsURLString) else {
            openFailed = true
            return
          }
          openURL(url) { accepted in openFailed = !accepted }
        }
        .appButton(.filled, fullWidth: true)
        .accessibilityIdentifier("locationSettings")
      }
      Button(s.r("cancel"), role: .cancel) {
        state.cancel()
        cancel()
      }
      .appButton(.outlined, fullWidth: true)
      .accessibilityIdentifier("communityJoinCancel")
    }
    .foregroundStyle(ink)
    .surfaceCard()
    .onChange(of: membership.access) { _, _ in complete() }
    .onChange(of: phase) { _, now in
      if now == .active { complete() }
    }
  }

  private func complete() {
    guard phase == .active else { return }
    membership.refresh()
    state.refresh(membership.access)
    if state == .joined { membership.join() }
  }

  private var guidance: String {
    if state == .restricted {
      return s.t("Location is restricted. Check Screen Time or contact your device administrator.",
        "Геолокация ограничена. Проверьте настройки экранного времени или обратитесь к администратору устройства.")
    }
    return s.t(
      "Allow location while using PlantDiseases. Approximate location is enough. If Location Services are off, turn them on under Privacy & Security in Settings.",
      "Разрешите доступ к геопозиции при использовании PlantDiseases. Достаточно примерной геопозиции. Если службы геолокации выключены, включите их в разделе «Конфиденциальность и безопасность» в настройках.")
  }
}

extension View {
  /// `lockNearbyPreview`: a non-member sees the strip blurred, without taps or VoiceOver,
  /// at least 144 high, with the filled join button (`App.Button.NearbyJoin`, `ic_map`)
  /// centred on it. A tap anywhere on it asks to join.
  func shareLocked(_ locked: Bool, join: @escaping () -> Void) -> some View {
    modifier(ShareLockedStrip(locked: locked, join: join))
  }
}

struct ShareLockedStrip: ViewModifier {
  @EnvironmentObject private var s: Store
  let locked: Bool
  let join: () -> Void

  func body(content: Content) -> some View {
    if locked {
      ZStack {
        content
          .blur(radius: 12)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        Color.clear.contentShape(Rectangle()).onTapGesture(perform: join)
          .accessibilityHidden(true)
        Button(action: join) { ButtonLabel(s.r("similar_scans_join_cta"), icon: "ic_map") }
          .appButton(.filled)
          .frame(minHeight: 52)
          .accessibilityIdentifier("nearbyJoin")
      }
      .frame(minHeight: 144)
      .clipped()
    } else {
      content
    }
  }
}

// MARK: the result's community entry

/// "Ask the community" on a result (`btn_ask_community`): a tonal button with
/// `ic_community` that posts the analysed photo and the verdict to the forum. Hidden for an
/// abstained scan, off while there is no connection; a guest signs in first. A member's
/// fresh scan is also published to the community here, as Android does after the analysis.
struct ShareScanButton: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @ObservedObject private var network = CommunityMapNetwork.shared
  let scan: Scan
  @State private var composing: ShareComposeItem?

  private var abstained: Bool {
    switch ScanShareCheck.of(scan.result) {
    case .uncertain, .notAPlant: return true
    default: return false
    }
  }

  var body: some View {
    if !abstained {
      Button {
        Task { await ask() }
      } label: {
        ButtonLabel(s.r("result_ask_community"), icon: "ic_community")
          .multilineTextAlignment(.center)
      }
      .appButton(.tonal, fullWidth: true)
      .disabled(!network.online || s.demo)
      .accessibilityIdentifier("askCommunity")
      .task(id: scan.id) {
        await ShareUploader.shared.shareIfMember(
          scan, photo: s.photo(scan), signedIn: session.signedIn, locale: s.locale, demo: s.demo)
      }
      .sheet(item: $composing) { item in
        NavigationStack {
          ForumComposer(mode: .scan(item.attachment)) { _ in composing = nil }
        }
        .signInGate()
      }
    }
  }

  private func ask() async {
    guard await session.requireAccount(.post) else { return }
    guard case .ready(let share) = ScanShareCheck.of(scan.result),
      let jpeg = try? Data(contentsOf: s.photo(scan))
    else {
      s.message = s.r("forum_scan_unavailable")
      return
    }
    composing = ShareComposeItem(attachment: ScanAttachment(share: share, jpeg: jpeg))
  }
}

struct ShareComposeItem: Identifiable {
  let id = UUID()
  let attachment: ScanAttachment
}

// MARK: similar scans

/// The "Similar scans in your country" card of a result (`card_similar_scans`): other
/// people's scans of the same problem on the same species. Members get the scans near
/// them; everyone else a blurred preview with the join button. It stays hidden for an
/// abstained scan. A failed request can be retried in place.
struct ShareSimilarScans: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @ObservedObject private var membership = ShareMembership.shared
  let scan: Scan
  @State private var reply: CommunityScans?
  @State private var shown = [CommunityScanItem]()
  @State private var asking = false
  @State private var failure: ForumRefusal?
  @State private var retry = 0
  @State private var loadedForMember: Bool?
  private struct Load: Equatable {
    let member: Bool
    let retry: Int
    let scan: UUID
  }
  @State private var photo: ShareSimilarPhoto?

  private var disease: String? {
    guard scan.result.reason == nil else { return nil }
    return scan.result.class_name
  }

  var body: some View {
    VStack(spacing: 0) {
      if asking && !membership.isMember {
        ShareJoinDialog { asking = false }
      } else if let failure {
        ErrorNotice(text: s.forumError(failure)) { retry += 1 }
      } else if let reply, disease != nil, loadedForMember == membership.isMember {
        card(reply)
      } else if membership.isMember && disease != nil && !s.demo {
        ProgressView()
      }
    }
    .onAppear { membership.refresh() }
    .task(id: Load(member: membership.isMember, retry: retry, scan: scan.id)) {
      if membership.isMember { asking = false }
      await load()
    }
    .fullScreenCover(item: $photo) { item in
      CommunityPhotoViewer(urls: [item.url], start: 0)
    }
  }

  private func card(_ reply: CommunityScans) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Space.sm) {
        Icon("ic_garden", size: 22).foregroundStyle(tone("primary"))
        Text(s.r("similar_scans_title")).appFont(.title).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      Text(subtitle(reply)).appFont(.bodySmall).foregroundStyle(ink)
        .padding(.top, Space.xs)
      if shown.isEmpty {
        Text(s.r("similar_scans_empty")).appFont(.body).foregroundStyle(ink)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
          .padding(Space.lg)
          .padding(.top, Space.md)
      } else {
        strip.shareLocked(!membership.isMember) { asking = true }
          .padding(.top, Space.md)
      }
    }
    .surfaceCard()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("similarScans")
  }

  private var strip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: Space.md) {
        ForEach(shown) { item in
          Button {
            open(item)
          } label: {
            ShareSimilarCell(item: item)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.trailing, Space.md)
    }
  }

  private func region(_ reply: CommunityScans) -> String {
    let name =
      s.russian
      ? (reply.country_name_ru ?? reply.summary?.country_name_ru)
      : (reply.country_name_en ?? reply.summary?.country_name_en)
    return name ?? s.r("community_scope_global")
  }

  private func subtitle(_ reply: CommunityScans) -> String {
    if membership.isMember && !shown.isEmpty {
      return s.rq("similar_scans_subtitle_count", shown.count, shown.count, region(reply))
    }
    return s.r("similar_scans_subtitle_region", region(reply))
  }

  private func open(_ item: CommunityScanItem) {
    guard let url = CommunityAPI.thumbURL(item.thumb_path) else {
      failure = ForumRefusal(APIError.invalid)
      return
    }
    photo = ShareSimilarPhoto(url: url)
    // A view counts for a signed-in member only; the server ignores the owner's own.
    if session.signedIn, let id = item.scan_id, let request = try? CommunityAPI.view([id]) {
      Task { _ = try? await API.send(request) }
    }
  }

  private func load() async {
    guard !s.demo, let disease else { return }
    failure = nil
    let member = membership.isMember
    let species = scan.result.species?.best?.scientific_name
    let location = member ? await membership.locate() : nil
    guard !Task.isCancelled, member == membership.isMember else { return }
    do {
      let page: CommunityScans = try await API.fetch(
        ShareSimilar.request(disease: disease, species: species, location: location))
      let similar = ShareSimilar.filter(page.items, disease: disease, species: species)
      var items = member ? similar : ShareSimilar.lockedItems(similar: similar, recent: page.items)
      if items.isEmpty && !member {
        let recent: CommunityScans = try await API.fetch(
          ShareSimilar.request(disease: nil, species: nil, location: nil))
        items = recent.items
      }
      guard !Task.isCancelled, member == membership.isMember else { return }
      loadedForMember = member
      shown = items
      reply = page
    } catch {
      guard !Task.isCancelled, member == membership.isMember else { return }
      reply = nil
      failure = ForumRefusal(error)
    }
  }
}

struct ShareSimilarPhoto: Identifiable {
  let url: URL
  var id: String { url.absoluteString }
}

/// One cell of the similar-scans strip (`item_similar_scan`): a 160 wide card on
/// `surface_container`, the 96 high photo, then the diagnosis, the distance and the time.
struct ShareSimilarCell: View {
  @EnvironmentObject var s: Store
  let item: CommunityScanItem

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ShareScanPhoto(url: CommunityAPI.thumbURL(item.thumb_path))
        .frame(width: 160, height: 96)
        .clipped()
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(s.t(ForumLabels.condition(item.disease)))
          .appFont(.bodyMedium).foregroundStyle(ink).lineLimit(2)
        if let km = ShareSimilar.kilometres(item.distance_km) {
          Text(s.r("community_distance_near", km)).appFont(.captionCaps).foregroundStyle(ink)
            .lineLimit(1)
        }
        Text(s.ago(item.created_at)).appFont(.captionCaps).foregroundStyle(ink)
      }
      .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
    }
    .frame(width: 160, alignment: .leading)
    .background(tone("surface_container"))
    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
  }
}

/// A shared scan's photo: the shimmer while it loads, `surface_variant` when there is none.
struct ShareScanPhoto: View {
  let url: URL?

  var body: some View {
    ZStack {
      tone("surface_variant")
      if let url {
        AsyncImage(url: url) { phase in
          if let image = phase.image {
            image.filledPhoto()
          } else if phase.error != nil {
            Color.clear
          } else {
            ShimmerBlock(corner: 0)
          }
        }
      }
    }
    .accessibilityHidden(true)
  }
}
