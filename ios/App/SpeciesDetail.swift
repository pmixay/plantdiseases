import SwiftUI

/// The only species page (Android `SpeciesDetailActivity`, `activity_species_detail.xml`):
/// the Wikipedia photo and a strip of more photos, the name, then folding sections in
/// Android's order: About the plant, the care plan card, Fertiliser and feeding, Tips, the
/// pet toxicity card, Flowering by month, Native range, the lunar calendar, Diseases and
/// pests, and the community's scans of this species.
struct SpeciesDetail: View {
  @EnvironmentObject var s: Store
  let name: String
  var common: String? = nil
  @State private var info: SpeciesInfo?
  @State private var infoDone = false
  @State private var partialFailure = false
  @State private var retry = 0
  @State private var savedOnly = false
  @State private var profile: SpeciesProfile?
  @State private var profileDone = false
  @State private var care: ScanCarePlan?
  @State private var careFailed = false
  @State private var diseases: [SpeciesDiseases.Item]?
  @State private var community: [SpeciesCommunityScans.Item]?
  @State private var viewer: ResultPhotoStart?
  @State private var attribution = false
  @State private var extractOpen = false
  @State private var problemsOpen = false
  @State private var aboutOpen = true
  @State private var feedOpen = false
  @State private var tipsOpen = false
  @State private var floweringOpen = false
  @State private var rangeOpen = false
  @State private var lunarOpen = false
  @State private var diseasesOpen = false

  init(name: String, common: String? = nil) {
    self.name = name
    self.common = common
  }

  private var scientific: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var title: String {
    let clean = common?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return clean.isEmpty ? scientific : clean
  }
  private var category: PlantCategory {
    PlantCategoryClassifier.classify(scientific: scientific, common: common)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        hero
        VStack(alignment: .leading, spacing: Space.md) {
          summary
          if partialFailure {
            ErrorNotice(text: s.t("Some plant details couldn’t load.",
              "Не удалось загрузить часть сведений о растении.")) { retry += 1 }
          }
          aboutSection
          careCard
          if let care { feedingSection(care) }
          if let care { tipsSection(care) }
          if SpeciesFacts.showsToxicity(care), let care { toxicityCard(care) }
          floweringSection
          rangeSection
          lunarSection
          diseasesSection
          communitySection
        }
        .padding(.horizontal, Space.gutter).padding(.top, Space.lg).padding(.bottom, Space.xl3)
      }
    }
    .pageTitle(title)
    .wikipediaAttribution(info, isPresented: $attribution)
    .fullScreenCover(item: $viewer) { start in
      CommunityPhotoViewer(urls: start.urls, start: start.index)
    }
    .task(id: name + s.locale + String(retry)) { await load() }
  }

  // MARK: header

  @ViewBuilder private var hero: some View {
    let photos = info?.photos ?? []
    VStack(alignment: .leading, spacing: 0) {
      Button {
        if !photos.isEmpty { viewer = ResultPhotoStart(urls: photos, index: 0) }
      } label: {
        Group {
          if let url = photos.first {
            RemotePhoto(url: url, corner: 0)
          } else {
            PhotoPlaceholder()
          }
        }
        .frame(height: 220).frame(maxWidth: .infinity).clipped()
      }
      .buttonStyle(.plain)
      .disabled(photos.isEmpty)
      .accessibilityLabel(Text(s.r("photo_viewer_indicator", 1, photos.count)))
      .accessibilityHidden(photos.isEmpty)
      if photos.count > 1 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.sm) {
            ForEach(Array(photos.dropFirst().prefix(6).enumerated()), id: \.offset) { index, url in
              Button {
                viewer = ResultPhotoStart(urls: photos, index: index + 1)
              } label: {
                RemotePhoto(url: url, corner: Radius.small).frame(width: 120, height: 120)
              }
              .buttonStyle(.plain)
              .accessibilityLabel(Text(s.r("photo_viewer_indicator", index + 2, photos.count)))
            }
          }
          .padding(.horizontal, Space.gutter)
        }
        .padding(.top, Space.md)
      }
    }
  }

  private var summary: some View {
    VStack(alignment: .leading, spacing: Space.xxs) {
      Text(title).appFont(size: TextSize.headline, weight: .bold).foregroundStyle(ink)
      if title.lowercased() != scientific.lowercased() {
        Text(scientific).appFont(.bodySmall).italic().foregroundStyle(ink)
      }
      if savedOnly {
        Text(s.r("offline_saved_data_note")).appFont(.caption).foregroundStyle(tone("warning_amber"))
          .padding(.top, Space.xs)
      }
      if !infoDone {
        ProgressView().tint(tone("primary")).padding(.top, Space.md)
      }
    }
  }

  // MARK: about

  private var aboutSection: some View {
    ExpandableSection(
      s.r("section_about_title"), icon: "ic_guide", subtitle: s.r("section_about_subtitle"),
      expanded: $aboutOpen
    ) {
      VStack(alignment: .leading, spacing: 0) {
        facts.sectionCard()
        Text(extractText).appFont(.body).foregroundStyle(ink)
          .lineLimit(extractOpen ? nil : 8)
          .padding(.top, Space.md)
        if extractText.count > 400 {
          Button {
            withAnimation(.easeOut(duration: 0.25)) { extractOpen.toggle() }
          } label: {
            HStack(spacing: Space.xs) {
              Text(extractOpen ? s.r("species_info_collapse") : s.r("species_info_expand"))
                .appFont(.bodyMedium)
              Icon(extractOpen ? "ic_chevron_up" : "ic_chevron_down", size: 18)
            }
            .foregroundStyle(tone("primary"))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        if info != nil {
          HStack(spacing: Space.xs) {
            if let page = info?.page_url, let url = URL(string: page) {
              Link(destination: url) {
                Text(s.r("identify_wikipedia")).appFont(.bodyMedium)
                  .foregroundStyle(tone("primary")).frame(minHeight: 44)
              }
            }
            Spacer()
            Button {
              attribution = true
            } label: {
              Icon("ic_info_outline", size: 20).foregroundStyle(mutedInk)
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(s.r("wikipedia_attribution_title")))
          }
          .padding(.top, Space.xs)
        }
      }
    }
  }

  private var extractText: String {
    if !infoDone { return s.r("identify_loading") }
    guard let info, let value = SpeciesFacts.extract(info) else { return s.r("identify_no_info") }
    switch value {
    case .plain(let text): return text
    case .genus(let text, let genus):
      let note = genus.map { s.r("species_info_genus_note", $0) } ?? s.r("species_info_genus_note_plain")
      return note + "\n\n" + text
    }
  }

  private var facts: some View {
    VStack(spacing: 0) {
      FactRow(icon: "ic_garden", label: s.r("about_fact_scientific"), value: scientific)
      Hairline()
      FactRow(icon: "ic_guide", label: s.r("about_fact_group"), value: categoryLabel)
      if let range = rangeSummary {
        Hairline()
        FactRow(icon: "ic_moon", label: s.r("about_fact_range"), value: range)
      }
      Hairline()
      FactRow(icon: "ic_shield_check", label: s.r("about_fact_difficulty"), value: difficulty)
    }
  }

  private var categoryLabel: String {
    switch category {
    case .fruiting: return s.r("lunar_cat_fruiting")
    case .root: return s.r("lunar_cat_root")
    case .leafy: return s.r("lunar_cat_leafy")
    case .flowering: return s.r("lunar_cat_flowering")
    case .succulent: return s.r("lunar_cat_succulent")
    case .foliage: return s.r("lunar_cat_foliage")
    case .herb: return s.r("lunar_cat_herb")
    }
  }

  private var difficulty: String {
    switch SpeciesFacts.difficulty(care, category: category) {
    case 1: return s.r("about_difficulty_easy")
    case 2: return s.r("about_difficulty_moderate")
    default: return s.r("about_difficulty_demanding")
    }
  }

  // MARK: care

  private var careCard: some View {
    CarePlanCard(
      cure: false, phase: carePhase, species: common ?? scientific, details: false,
      retry: { Task { await loadCare() } })
  }

  private var carePhase: CarePlanCard.Phase {
    if let care { return .plan(care, offline: false) }
    if careFailed || s.demo { return .failed(nil) }
    return .loading
  }

  private func feedingSection(_ plan: ScanCarePlan) -> some View {
    let guide = FeedingGuide.forCategory(category)
    let weeks = (plan.fertilise_weeks ?? 0) > 0 ? (plan.fertilise_weeks ?? 0) : guide.intervalWeeks
    let npk = plan.fertiliser_npk?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let soil = plan.soil_mix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let season = plan.season_note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return ExpandableSection(
      s.r("section_fertiliser_title"), icon: "ic_fertilize",
      subtitle: s.r("section_fertiliser_subtitle"), expanded: $feedOpen
    ) {
      VStack(alignment: .leading, spacing: Space.md) {
        VStack(alignment: .leading, spacing: 0) {
          heading(s.r("feed_heading_schedule"))
          FactRow(
            icon: "ic_fertilize", label: s.r("feed_row_interval"),
            value: s.rq("feed_every_weeks", weeks, weeks))
          FactRow(icon: "ic_shield_check", label: s.r("feed_row_npk"), value: npk.isEmpty ? guide.npk : npk)
          FactRow(
            icon: "ic_watering", label: s.r("feed_row_dose"),
            value: s.r("feed_dose_percent", guide.dosePercent))
          FactRow(icon: "ic_moon", label: s.r("feed_row_season"), value: seasonLabel(guide.seasonMonths))
          FactRow(
            icon: "ic_garden", label: s.r("feed_row_soil"), value: soil.isEmpty ? s.r(guide.soilKey) : soil)
        }
        .sectionCard()
        VStack(alignment: .leading, spacing: Space.xs) {
          heading(s.r("feed_heading_cautions"))
          ForEach(guide.cautionKeys, id: \.self) { key in
            BulletRow(text: s.r(key), dot: tone("warning_amber"))
          }
          ForEach(FeedingGuide.universalRuleKeys, id: \.self) { key in
            BulletRow(text: s.r(key))
          }
          if !season.isEmpty { BulletRow(text: season) }
        }
        .sectionCard()
      }
    }
  }

  private func heading(_ text: String) -> some View {
    Text(text).appFont(.title).foregroundStyle(ink).padding(.bottom, Space.xs)
      .accessibilityAddTraits(.isHeader)
  }

  private func seasonLabel(_ months: ClosedRange<Int>) -> String {
    if months.lowerBound == 1 && months.upperBound == 12 { return s.r("feed_season_year_round") }
    let names = s.ra("flowering_month_names")
    var start = months.lowerBound
    var end = months.upperBound
    if Hemisphere.isSouthern() {
      let mirrored = Hemisphere.mirrorRange(months)
      start = mirrored.start
      end = mirrored.end
    }
    guard names.count == 12 else { return "\(start)-\(end)" }
    return s.r("feed_season_range", names[start - 1], names[end - 1])
  }

  private func tipsSection(_ plan: ScanCarePlan) -> some View {
    let general = s.ra(SpeciesFacts.tipsArray(category))
    let own = SpeciesFacts.planTips(plan)
    let flags = (plan.red_flags ?? []).filter {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    return ExpandableSection(
      s.r("section_tips_title"), icon: "ic_tips", subtitle: s.r("section_tips_subtitle"),
      expanded: $tipsOpen
    ) {
      VStack(alignment: .leading, spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.xs) {
          heading(s.r("tips_heading_general"))
          ForEach(general.indices, id: \.self) { BulletRow(text: general[$0]) }
        }
        .sectionCard()
        if !own.isEmpty {
          VStack(alignment: .leading, spacing: Space.xs) {
            heading(s.r("tips_heading_this_plant"))
            ForEach(own.indices, id: \.self) { BulletRow(text: own[$0]) }
          }
          .sectionCard()
        }
        if !flags.isEmpty {
          VStack(alignment: .leading, spacing: Space.xs) {
            heading(s.r("tips_heading_red_flags"))
            ForEach(flags.indices, id: \.self) {
              BulletRow(text: flags[$0], dot: tone("disease_red"))
            }
          }
          .sectionCard()
        }
      }
    }
  }

  private func toxicityCard(_ plan: ScanCarePlan) -> some View {
    let toxic = plan.toxic_to_pets == true
    let animals = SpeciesFacts.animals(plan.toxic_species_list).map { animal -> String in
      switch animal {
      case .cats: return s.r("toxicity_animal_cats")
      case .dogs: return s.r("toxicity_animal_dogs")
      case .horses: return s.r("toxicity_animal_horses")
      case .other(let word): return word
      }
    }
    let who = animals.isEmpty ? s.r("toxicity_animal_cats") : animals.joined(separator: ", ")
    return HStack(alignment: .top, spacing: Space.md) {
      if toxic {
        Icon("ic_warning", size: 28, tinted: true).foregroundStyle(tone("disease_red"))
      } else {
        Icon("ic_healthy", size: 28)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(toxic ? s.r("toxicity_toxic_title") : s.r("toxicity_safe_title")).appFont(.title)
          .foregroundStyle(ink)
        Text(toxic ? s.r("toxicity_toxic_body", who) : s.r("toxicity_safe_body")).appFont(.body)
          .foregroundStyle(ink)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .statusPanel(toxic ? .disease : .healthy)
    .accessibilityElement(children: .combine)
  }

  // MARK: profile

  @ViewBuilder private var floweringSection: some View {
    let months = floweringMonths
    if !profileDone || months != nil {
      ExpandableSection(
        s.r("flowering_title"), icon: "ic_garden", subtitle: s.r("flowering_subtitle"),
        expanded: $floweringOpen
      ) {
        if let months {
          VStack(alignment: .leading, spacing: Space.md) {
            SpeciesFloweringChart(months: months)
            let note = profile?.flowering?.indoor_note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !note.isEmpty { Text(note).appFont(.body).foregroundStyle(ink) }
            let conditions = profile?.flowering_conditions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !conditions.isEmpty {
              VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.sm) {
                  Icon("ic_light", size: 18).foregroundStyle(tone("primary"))
                  Text(s.r("flowering_conditions_title")).appFont(.title).foregroundStyle(ink)
                }
                Text(conditions).appFont(.body).foregroundStyle(ink)
              }
              .sectionCard()
            }
          }
        } else {
          loadingRow(s.r("flowering_loading"))
        }
      }
    }
  }

  private var floweringMonths: [Int]? {
    guard let months = profile?.months, months.contains(where: { $0 > 0 }) else { return nil }
    return Hemisphere.isSouthern() ? Hemisphere.rotateYear(months) : months
  }

  private var zones: [SpeciesProfile.Zone] {
    (profile?.native_range?.zones ?? []).filter {
      ($0.status == "grows_more" || $0.status == "grows_less")
        && !(($0.country ?? $0.country_code ?? "").isEmpty)
    }
  }

  private var rangeSummary: String? {
    guard !zones.isEmpty else { return nil }
    let text = profile?.native_range?.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.isEmpty ? nil : text
  }

  /// Android draws the zones on a world map; here they are a list of countries with Android's
  /// two status labels.
  @ViewBuilder private var rangeSection: some View {
    if !profileDone || !zones.isEmpty {
      ExpandableSection(
        s.r("native_range_title"), icon: "ic_map", subtitle: s.r("native_range_subtitle"),
        expanded: $rangeOpen
      ) {
        if profileDone {
          VStack(alignment: .leading, spacing: Space.md) {
            if let summary = rangeSummary {
              Text(summary).appFont(.body).foregroundStyle(ink)
            }
            VStack(spacing: 0) {
              ForEach(Array(zones.enumerated()), id: \.offset) { index, zone in
                if index > 0 { Hairline() }
                HStack {
                  Text(zone.country ?? zone.country_code ?? "").appFont(.bodyMedium)
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                  StatusPill(
                    zone.growsMore ? s.r("native_range_grows_more") : s.r("native_range_grows_less"),
                    status: zone.growsMore ? .healthy : .warning)
                }
                .padding(.vertical, Space.sm)
              }
            }
            .sectionCard()
          }
        } else {
          loadingRow(s.r("native_range_loading"))
        }
      }
    }
  }

  private func loadingRow(_ text: String) -> some View {
    HStack(spacing: Space.md) {
      ProgressView().tint(tone("primary"))
      Text(text).appFont(.body).foregroundStyle(ink)
    }
  }

  private var lunarSection: some View {
    var plant = Plant(name: title)
    plant.species = common ?? ""
    plant.scientificName = scientific
    return ExpandableSection(
      s.r("lunar_title"), icon: "ic_moon", subtitle: s.r("lunar_subtitle"), expanded: $lunarOpen
    ) {
      PlantLunar(plant: plant)
    }
  }

  // MARK: problems and community

  private struct ProblemRow {
    let name: String
    let note: String?
    let guide: String?
  }

  private var problems: [ProblemRow] {
    let list = (diseases ?? []).filter {
      !($0.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    if !list.isEmpty {
      return list.map { item in
        let byName = GuideTopics.all.first {
          $0.name(s.russian).lowercased() == (item.name ?? "").lowercased()
        }
        return ProblemRow(
          name: item.name ?? "", note: item.note,
          guide: byName?.id ?? SpeciesLabels.guideKey(item.doc_key))
      }
    }
    let content = AndroidContent.bundled
    return GuideTopics.all.filter { $0.category == .diseases || $0.category == .pests }.map { topic in
      let card = content?.cards[topic.id]
      return ProblemRow(
        name: topic.name(s.russian),
        note: card.map { s.russian ? $0.descriptionRu : $0.descriptionEn }, guide: topic.id)
    }
  }

  private var diseasesSection: some View {
    ExpandableSection(
      s.r("section_diseases_title"), icon: "ic_pest", subtitle: s.r("section_diseases_subtitle"),
      expanded: $diseasesOpen
    ) {
      VStack(alignment: .leading, spacing: 0) {
        Text(s.r("species_common_problems")).appFont(.title).foregroundStyle(ink)
        if diseases == nil && !s.demo {
          ProgressView().tint(tone("primary")).padding(.top, Space.sm)
        } else {
          let rows = problems
          let cap = SpeciesFacts.collapsedProblems
          let shown = problemsOpen ? rows : Array(rows.prefix(cap))
          ForEach(Array(shown.enumerated()), id: \.offset) { _, row in
            problemRow(row).padding(.top, Space.sm)
          }
          if rows.count > cap {
            Button {
              withAnimation(.easeOut(duration: 0.25)) { problemsOpen.toggle() }
            } label: {
              HStack(spacing: Space.xs) {
                Text(problemsOpen ? s.r("list_show_fewer") : s.r("list_show_all", rows.count))
                  .appFont(.bodyMedium)
                Icon(problemsOpen ? "ic_chevron_up" : "ic_chevron_down", size: 18)
              }
              .foregroundStyle(tone("primary"))
              .frame(minHeight: 44)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
  }

  @ViewBuilder private func problemRow(_ row: ProblemRow) -> some View {
    let label = HStack(alignment: .center, spacing: Space.md) {
      Icon("ic_disease", size: 32, tinted: true).foregroundStyle(tone("disease_red"))
      VStack(alignment: .leading, spacing: 2) {
        Text(row.name).appFont(.body).foregroundStyle(ink)
        if let note = row.note, !note.isEmpty {
          Text(note).appFont(.bodySmall).foregroundStyle(ink)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if row.guide != nil {
        Icon("ic_chevron_right", size: 20).foregroundStyle(mutedInk)
      }
    }
    .padding(Space.md)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
    .contentShape(Rectangle())
    if let key = row.guide {
      NavigationLink {
        GuideTopicView(topic: GuideTopic(id: key))
      } label: {
        label
      }
      .buttonStyle(.plain)
    } else {
      label
    }
  }

  @ViewBuilder private var communitySection: some View {
    if let community {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(s.r("species_community_nearby")).appFont(.title).foregroundStyle(ink)
        if community.isEmpty {
          Text(s.r("species_community_empty")).appFont(.body).foregroundStyle(ink)
        } else {
          let urls = community.compactMap(\.thumb)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Space.sm) {
              ForEach(community) { item in
                Button {
                  if let url = item.thumb, let index = urls.firstIndex(of: url) {
                    viewer = ResultPhotoStart(urls: urls, index: index)
                  }
                } label: {
                  VStack(alignment: .leading, spacing: Space.xs) {
                    RemotePhoto(url: item.thumb, corner: Radius.small).frame(width: 120, height: 96)
                    Text(ResultCopy.className(item.disease ?? "", s.russian)).appFont(.caption)
                      .foregroundStyle(ink).lineLimit(1)
                  }
                  .frame(width: 120, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(item.thumb == nil)
              }
            }
          }
        }
      }
      .padding(.top, Space.sm)
    }
  }

  // MARK: data

  private func load() async {
    partialFailure = false
    let key = SpeciesCache.key(scientific, s.locale)
    if let cached = SpeciesCache.info[key] {
      info = cached
      infoDone = true
    }
    if let cached = SpeciesCache.profile[key] {
      profile = cached
      profileDone = true
    }
    guard !s.demo else {
      infoDone = true
      profileDone = true
      diseases = []
      return
    }
    async let loadedInfo: SpeciesInfo? = try? await API.fetch(
      ScanRequests.speciesInfo(scientific, locale: s.locale))
    async let loadedProfile: SpeciesProfile? = try? await API.fetch(
      ScanRequests.speciesProfile(scientific, common: common, locale: s.locale))
    async let loadedDiseases: SpeciesDiseases? = try? await API.fetch(
      ScanRequests.speciesDiseases(scientific, common: common, locale: s.locale))
    async let loadedCommunity: SpeciesCommunityScans? = try? await API.fetch(
      ScanRequests.communityBySpecies(scientific))
    async let careDone: Void = loadCare()
    let (i, p, d, c) = await (loadedInfo, loadedProfile, loadedDiseases, loadedCommunity)
    _ = await careDone
    guard !Task.isCancelled else { return }
    partialFailure = i == nil || p == nil || d == nil || c == nil
    if let i {
      if i.hasContent {
        info = i
        SpeciesCache.info[key] = i
      }
      savedOnly = false
    } else if info != nil {
      savedOnly = true
    }
    infoDone = true
    if let p, p.hasContent {
      profile = p
      SpeciesCache.profile[key] = p
    }
    profileDone = true
    diseases = d?.available == false ? [] : (d?.diseases ?? [])
    community = c?.items
  }

  private func loadCare() async {
    guard !s.demo else { return }
    careFailed = false
    do {
      let reply: ScanCarePlan = try await API.fetch(
        ScanRequests.carePlan(
          disease: "healthy", species: scientific, locale: s.locale, purpose: "species",
          season: Hemisphere.carePlanSeason()))
      if reply.available == false { careFailed = true } else { care = reply }
    } catch {
      careFailed = true
    }
  }
}

/// Android's `FloweringChartView`: twelve month bars, none, occasional or peak, with the
/// month initials under them.
struct SpeciesFloweringChart: View {
  @EnvironmentObject var s: Store
  let months: [Int]

  var body: some View {
    let initials = s.ra("flowering_month_initials")
    let names = s.ra("flowering_month_names")
    HStack(alignment: .bottom, spacing: Space.xs) {
      ForEach(0..<12, id: \.self) { i in
        let level = months.indices.contains(i) ? months[i] : 0
        VStack(spacing: Space.xs) {
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(fill(level))
            .frame(height: level == 2 ? 44 : level == 1 ? 28 : 12)
          Text(initials.indices.contains(i) ? initials[i] : SpeciesLabels.month(i, s.russian))
            .appFont(.caption).foregroundStyle(ink)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          Text(
            s.r(
              "flowering_accessibility_month_intensity",
              names.indices.contains(i) ? names[i] : SpeciesLabels.month(i, s.russian),
              levelName(level))))
      }
    }
    .frame(height: 70, alignment: .bottom)
  }

  private func fill(_ level: Int) -> Color {
    switch level {
    case 2: return tone("primary")
    case 1: return tone("primary_light")
    default: return tone("surface_variant")
    }
  }

  private func levelName(_ level: Int) -> String {
    switch level {
    case 2: return s.r("flowering_level_peak")
    case 1: return s.r("flowering_level_occasional")
    default: return s.r("flowering_level_none")
    }
  }
}

struct SpeciesPhotoItem: Identifiable {
  let url: URL
  var id: String { url.absoluteString }
}

/// The photos and the first one a full-screen viewer opens on.
struct ResultPhotoStart: Identifiable {
  let urls: [URL]
  let index: Int
  var id: Int { index }
}
