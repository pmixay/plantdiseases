import SwiftUI

/// The Home tab, as Android's `HomeFragment` (`fragment_home.xml`): the page header with
/// the notifications bell, the greeting, the two main actions, the tools row, then the
/// popular-species, popular-diseases and guide carousels. Home keeps working offline: the
/// species row falls back to the bundled list and says so.
struct Home: View {
  @EnvironmentObject var s: Store
  @ObservedObject private var notifications = NotificationsCenter.shared
  @State private var popular: PopularBundle?
  @State private var live = false
  @State private var failed = false
  @State private var showNotifications = false
  @State private var showGuide = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        HomeHeader(unread: notifications.unread) { showNotifications = true }
        primaryActions.padding(.top, Space.lg).padding(.horizontal, Space.gutter)
        HomeTools().padding(.top, Space.md).padding(.horizontal, Space.gutter)
        speciesSection.padding(.top, Space.xl)
        diseasesSection
        guideSection.padding(.top, Space.xl)
      }
      .padding(.bottom, Space.xl3)
    }
    .tabPage()
    .softScrollEdges()
    .navigationDestination(isPresented: $showNotifications) { NotificationsView() }
    .navigationDestination(isPresented: $showGuide) { Guide() }
    .task(id: s.locale) { await load() }
    .refreshable { await load() }
  }

  /// `home_primary_actions`: the dark green scan card and the light identify card, equal
  /// height.
  private var primaryActions: some View {
    HStack(alignment: .top, spacing: Space.lg) {
      Button {
        s.tab = 2
      } label: {
        HomePrimaryCard(
          icon: "ic_scan_leaf", title: s.r("home_scan_title"), text: s.r("home_scan_sub"),
          prominent: true)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("homeScan")
      NavigationLink {
        SpeciesIdentifyView()
      } label: {
        HomePrimaryCard(
          icon: "ic_identify_sprig", title: s.r("home_identify_title"),
          text: s.r("home_identify_sub"), prominent: false)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("homeIdentify")
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  /// `section_species`: the popular species of the scope, or the bundled list.
  private var speciesSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(speciesTitle).appFont(size: TextSize.titleSmall, weight: .bold).foregroundStyle(ink)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        if failed && !live {
          Text(s.r("offline_saved_data_note")).appFont(.caption).foregroundStyle(ink)
        }
      }
      .padding(.horizontal, Space.gutter)
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: Space.md) {
          ForEach(HomeFeed.species(popular, russian: s.russian)) { card in
            NavigationLink {
              SpeciesDetail(name: card.scientific)
            } label: {
              SpeciesCarouselCard(card: card)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("species." + card.scientific)
          }
        }
        .padding(.horizontal, Space.gutter)
      }
    }
  }

  /// `section_popular`: hidden when the scope has no disease the guide covers.
  @ViewBuilder private var diseasesSection: some View {
    let cards = HomeFeed.diseases(popular)
    if !cards.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(s.r("home_popular_diseases")).appFont(size: TextSize.titleSmall, weight: .bold)
          .foregroundStyle(ink).padding(.horizontal, Space.gutter)
          .accessibilityAddTraits(.isHeader)
        DiseaseCarousel(cards: cards)
      }
      .padding(.top, Space.xl)
    }
  }

  /// The guide row: every disease and pest article, with "See all".
  private var guideSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      SectionHeader(
        title: s.r("home_disease_guide"), action: s.r("home_see_all"),
        run: { showGuide = true }
      )
      .padding(.horizontal, Space.gutter)
      .accessibilityIdentifier("guideAll")
      DiseaseCarousel(cards: HomeFeed.guideCards)
    }
  }

  private var speciesTitle: String {
    switch HomeFeed.title(popular, russian: s.russian) {
    case .near(let region): return s.r("home_popular_near", region)
    case .country(let country): return s.r("home_popular_in_country", country)
    case .worldwide: return s.r("home_popular_worldwide")
    }
  }

  /// Loads the worldwide popular bundle (the iPhone app sends no location). A bundle with
  /// no items keeps what is on screen, as on Android.
  private func load() async {
    guard !s.demo else { return }
    do {
      let bundle: PopularBundle = try await API.fetch(HomeFeed.popular(locale: s.locale))
      failed = false
      if !(bundle.items ?? []).isEmpty {
        popular = bundle
        live = true
      }
    } catch {
      failed = true
    }
  }
}

/// The top of Home: the page title with the bell (its count of unread notifications) and
/// the greeting of the hour.
struct HomeHeader: View {
  @EnvironmentObject var s: Store
  let unread: Int
  let openNotifications: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(s.r("tab_home")) {
        HeaderIconButton(
          icon: "ic_bell", label: s.r("notifications_cd"), badge: unread,
          action: openNotifications
        )
        .accessibilityIdentifier("notifications")
      }
      Text(greeting).appFont(size: TextSize.headline, weight: .medium).foregroundStyle(ink)
        .padding(.top, Space.xs).padding(.horizontal, Space.gutter)
        .accessibilityIdentifier("homeGreeting")
    }
  }

  private var greeting: String {
    switch HomeGreeting(hour: Calendar.current.component(.hour, from: Date())) {
    case .morning: return s.r("home_greeting_morning")
    case .day: return s.r("home_greeting_day")
    case .evening: return s.r("home_greeting_evening")
    case .night: return s.r("home_greeting_night")
    }
  }
}

/// `card_scan` and `card_identify`: a 36pt icon, a 16 bold title and a caption over the
/// 92pt `home_botanical` leaves in the top corner, on `primary_dark` (scan) or
/// `surface_container` (identify), `radius_lg`, flat with no outline.
struct HomePrimaryCard: View {
  let icon: String
  let title: String
  let text: String
  let prominent: Bool

  var body: some View {
    let ink2 = prominent ? tone("on_primary") : ink
    let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      Icon(icon, size: 36).foregroundStyle(prominent ? tone("on_primary") : tone("primary_dark"))
      Text(title).appFont(size: TextSize.titleSmall, weight: .bold).foregroundStyle(ink2)
        .padding(.top, Space.sm)
      Text(text).appFont(.caption).foregroundStyle(ink2)
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(alignment: .topTrailing) {
      Icon("home_botanical", size: 92).foregroundStyle(watermark)
    }
    .background(prominent ? tone("primary_dark") : tone("surface_container"), in: shape)
    .clipShape(shape)
    .contentShape(shape)
    .accessibilityElement(children: .combine)
  }

  /// The leaves' tint, fixed in both themes as on Android: white at 0x29 on the scan card,
  /// #16A34A at 0x20 on the identify card.
  private var watermark: Color {
    prominent
      ? Color.white.opacity(41.0 / 255)
      : Color(red: 22.0 / 255, green: 163.0 / 255, blue: 74.0 / 255).opacity(32.0 / 255)
  }
}

/// `home_quick_tools`: four equal tiles (`HomeToolTile`) on the `bg_tool_strip` band
/// (`surface_container_low`, 24 corners, 4pt inside): light meter, water calculator,
/// symptom check, guide. Each tile shows the short name and reads the full one.
struct HomeTools: View {
  @EnvironmentObject var s: Store

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      NavigationLink {
        LightMeterView()
      } label: {
        tile("ic_light", short: "home_short_light", full: "home_tool_light")
      }
      .buttonStyle(.plain).accessibilityIdentifier("lightMeter")
      NavigationLink {
        WaterCalculatorView()
      } label: {
        tile("ic_watering", short: "home_short_water", full: "home_tool_water")
      }
      .buttonStyle(.plain).accessibilityIdentifier("waterCalculator")
      symptoms
      NavigationLink {
        Guide()
      } label: {
        tile("ic_guide", short: "home_short_guide", full: "home_tool_guide")
      }
      .buttonStyle(.plain).accessibilityIdentifier("guide")
    }
    .padding(.horizontal, 4)
    .background(
      tone("surface_container_low"), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
  }

  @ViewBuilder private var symptoms: some View {
    if let content = AndroidContent.bundled {
      NavigationLink {
        Symptoms(content: content)
      } label: {
        tile("ic_disease", short: "home_short_symptom", full: "home_tool_symptom")
      }
      .buttonStyle(.plain).accessibilityIdentifier("symptoms")
    } else {
      tile("ic_disease", short: "home_short_symptom", full: "home_tool_symptom")
        .accessibilityIdentifier("symptoms")
    }
  }

  /// `HomeToolTile`: the `primary` icon in a 42pt `icon_bg` circle (10pt inside) over a 12
  /// caption that keeps two lines, so the icons stay aligned across the row.
  private func tile(_ icon: String, short: String, full: String) -> some View {
    VStack(spacing: Space.xs) {
      IconBadge(icon: icon, size: 42, iconSize: 22, tint: tone("primary"))
      Text(s.r(short)).appFont(.caption).foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .lineLimit(2, reservesSpace: true)
        .padding(.horizontal, Space.xxs)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.sm)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(s.r(full))
  }
}

/// `item_carousel_species`: a 150-wide card, the species photo 110 high (the plant
/// placeholder until it loads), the name (14 medium, two lines) and the share of scans.
struct SpeciesCarouselCard: View {
  @EnvironmentObject var s: Store
  let card: HomeSpeciesCard
  @State private var resolved: URL?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      photo.frame(width: 150, height: 110).clipped()
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(card.title).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(2)
        if let percent = card.percent {
          Text(s.r("home_popular_percent", percent)).appFont(.caption).foregroundStyle(ink)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(width: 150)
    .background(tone("surface"))
    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
    .task(id: card.scientific) { await resolvePhoto() }
  }

  @ViewBuilder private var photo: some View {
    if let url = card.imageURL ?? resolved {
      RemotePhoto(url: url, corner: 0)
    } else {
      PhotoPlaceholder()
    }
  }

  /// The bundled list has no photos: like Android, ask species-info for the lead image.
  private func resolvePhoto() async {
    guard !s.demo, card.imageURL == nil, resolved == nil else { return }
    let info: SpeciesInfo? = try? await API.fetch(
      ScanRequests.speciesInfo(card.scientific, locale: s.locale))
    resolved = info?.photos.first
  }
}

/// A horizontal row of `item_carousel_disease` cards; a tap opens the guide article.
struct DiseaseCarousel: View {
  let cards: [HomeDiseaseCard]

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: Space.md) {
        ForEach(cards) { card in
          NavigationLink {
            GuideTopicView(topic: GuideTopic(id: card.classKey ?? card.guideID))
          } label: {
            DiseaseCarouselCard(card: card)
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("disease." + card.guideID)
        }
      }
      .padding(.horizontal, Space.gutter)
    }
  }
}

/// `item_carousel_disease`: a 150-wide card with an 84-high `disease_red_bg` header that
/// shows the example photo, or the article's icon in `disease_red` until it loads; the
/// name and either the share of scans or the "Guide" tag.
struct DiseaseCarouselCard: View {
  @EnvironmentObject var s: Store
  let card: HomeDiseaseCard

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.frame(width: 150, height: 84).clipped()
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(title).appFont(.bodyMedium).foregroundStyle(ink).lineLimit(2)
        Text(subtitle).appFont(.caption).foregroundStyle(ink).lineLimit(1)
      }
      .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(width: 150)
    .background(tone("surface"))
    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
  }

  private var subtitle: String {
    if let percent = card.percent { return s.r("home_popular_percent", percent) }
    return card.classKey == nil ? s.r("home_guide_tag") : ""
  }

  @ViewBuilder private var header: some View {
    ZStack {
      tone("disease_red_bg")
      DiseaseGuideIcon(guideID: card.guideID).foregroundStyle(tone("disease_red"))
      if !s.demo, let url = HomeFeed.photoURL(guideID: card.guideID) {
        AsyncImage(url: url) { phase in
          if let image = phase.image {
            image.resizable().scaledToFill()
          } else {
            Color.clear
          }
        }
      }
    }
  }

  private var title: String { DiseaseCarouselCard.title(card.guideID, s) }

  /// The title of a guide article, from Android's guide strings.
  static func title(_ guideID: String, _ s: Store) -> String {
    switch guideID {
    case "powdery_mildew": return s.r("guide_powdery_mildew_title")
    case "leaf_spot": return s.r("guide_leaf_spot_title")
    case "blight": return s.r("guide_blight_title")
    case "root_rot": return s.r("guide_root_rot_title")
    case "leaf_mold": return s.r("guide_leaf_mold_title")
    case "viral_disease": return s.r("guide_viral_disease_title")
    case "rust": return s.r("guide_rust_title")
    case "botrytis": return s.r("guide_botrytis_title")
    case "spider_mites": return s.r("guide_spider_mites_title")
    case "aphids": return s.r("guide_aphids_title")
    case "mealybugs": return s.r("guide_mealybugs_title")
    case "scale_insects": return s.r("guide_scale_insects_title")
    case "leaf_scorch_underwatering": return s.r("guide_leaf_scorch_underwatering_title")
    case "nutrient_deficiency": return s.r("guide_nutrient_deficiency_title")
    case "edema": return s.r("guide_edema_title")
    case "sunburn_or_scorch": return s.r("guide_sunburn_or_scorch_title")
    case "pests": return s.r("guide_pests_title")
    case "healthy": return s.r("guide_healthy_title")
    default: return guideID
    }
  }
}

/// The icon of a guide article (`GuideDataProvider.iconRes`), 40pt, tinted with the
/// current foreground style as Android tints it in the carousel.
struct DiseaseGuideIcon: View {
  let guideID: String

  var body: some View {
    switch guideID {
    case "powdery_mildew": Icon("ic_disease_powdery_mildew", size: 40, tinted: true)
    case "leaf_spot": Icon("ic_disease_leaf_spot", size: 40, tinted: true)
    case "blight": Icon("ic_disease_blight", size: 40, tinted: true)
    case "root_rot": Icon("ic_disease_root_rot", size: 40, tinted: true)
    case "leaf_mold": Icon("ic_disease_leaf_mold", size: 40, tinted: true)
    case "viral_disease": Icon("ic_disease_viral", size: 40, tinted: true)
    case "rust": Icon("ic_disease_rust", size: 40, tinted: true)
    case "botrytis": Icon("ic_disease_botrytis", size: 40, tinted: true)
    case "leaf_scorch_underwatering": Icon("ic_watering", size: 40)
    case "nutrient_deficiency": Icon("ic_care", size: 40)
    case "edema": Icon("ic_disease", size: 40)
    case "sunburn_or_scorch": Icon("ic_light", size: 40)
    case "healthy": Icon("ic_healthy", size: 40)
    default: Icon("ic_pest", size: 40)
    }
  }
}
