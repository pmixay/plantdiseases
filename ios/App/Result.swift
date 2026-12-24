import SwiftUI

/// The scan result (Android `activity_result.xml`, `ResultActivity` and its controllers), in
/// Android's order: the photo with the leaf boxes, the status card, the species card, the
/// pipeline warning, the doctor and community actions, the cure plan, similar scans, the
/// alternatives, feedback and the symptom checker. A rejection keeps the photo, the status
/// card, the description, feedback and the symptom checker. The bottom bar holds Add to
/// garden, New scan and Share.
struct ResultView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  let scan: Scan
  @State private var plan: ScanCarePlan?
  @State private var planFailed = false
  @State private var planLimit: String?
  @State private var planLoading = false
  @State private var problem: ScanProblem?
  @State private var retry: (() -> Void)?
  @State private var photoOpen = false
  @State private var askDelete = false
  @State private var doctor = false
  @State private var appearance = false
  @State private var attach = false
  @State private var toast: String?

  init(scan: Scan) { self.scan = scan }

  private var d: Diagnosis { scan.result }
  private var state: ResultState { ResultState(d) }
  /// The scan as the garden holds it now: adding it to a plant changes its link.
  private var current: Scan { s.garden.scans.first { $0.id == scan.id } ?? scan }

  var body: some View {
    let state = self.state
    ScrollView {
      VStack(alignment: .leading, spacing: Space.md) {
        photo(state)
        statusCard(state)
        if let problem { ScanProblemCard(problem: problem, retry: retry) }
        if state.rejected {
          description(state)
        } else {
          // The warning reads with the verdict it hedges, above the species card.
          if let notice = state.notice { warningCard(notice) }
          if state.showsSpecies, let name = ResultState.speciesName(d) {
            SpeciesInfoCard(name: name, common: d.species?.best?.common_name)
          }
          actionRow
          careCard
          ShareSimilarScans(scan: scan)
          if !state.alternatives.isEmpty { alternatives(state) }
        }
        FeedbackCard(scan: scan, kind: state.feedback)
        if state.showsSymptomChecker, let content = AndroidContent.bundled {
          NavigationLink {
            Symptoms(content: content)
          } label: {
            ButtonLabel(s.r("symptom_checker_entry_title"), icon: "ic_care")
          }
          .appButton(.tonal, fullWidth: true)
        }
      }
      .padding(.horizontal, Space.gutter).padding(.top, Space.sm).padding(.bottom, Space.xl2)
    }
    .softScrollEdges()
    .pageTitle(s.r("result_title"))
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button(ResultCopy.done(s)) { dismiss() }.accessibilityIdentifier("done")
      }
      ToolbarItem(placement: .topBarLeading) {
        Button {
          askDelete = true
        } label: {
          Icon("ic_delete", size: 22).foregroundStyle(ink)
        }
        .accessibilityLabel(Text(s.r("delete_scan")))
        .accessibilityIdentifier("deleteScan")
      }
    }
    .bottomBar { bottomActions(state) }
    .snackbar($toast)
    .alert(s.r("delete_scan"), isPresented: $askDelete) {
      Button(s.r("cancel"), role: .cancel) {}
      Button(s.r("delete"), role: .destructive) { s.deleteScan(scan) }
    } message: {
      Text(s.r("delete_scan_confirm"))
    }
    .fullScreenCover(isPresented: $photoOpen) {
      if let image = s.image(scan) { PhotoViewer(image: image) }
    }
    .sheet(isPresented: $doctor) {
      DoctorView(scan: current).signInGate()
    }
    .sheet(isPresented: $appearance) {
      ResultAppearance(
        classKey: ResultVerdict.classKey(d), name: d.title(s.russian),
        description: (s.russian ? d.description_ru : d.description) ?? "")
    }
    .sheet(isPresented: $attach) {
      ResultGardenSheet(scan: current) { message in toast = message }.signInGate().sheetMessages()
    }
    .task(id: scan.id) {
      if d.offersFrontier { await s.refresh() }
      await loadPlan()
    }
  }

  // MARK: photo

  private func photo(_ state: ResultState) -> some View {
    Button {
      guard s.image(scan) != nil else {
        toast = s.r("image_load_error")
        return
      }
      photoOpen = true
    } label: {
      ZStack(alignment: .bottomLeading) {
        if let image = s.image(scan) {
          Color.clear
            .overlay { Image(uiImage: image).resizable().scaledToFill() }
            .overlay { leafBoxes(image, state) }
            .clipped()
        } else {
          PhotoPlaceholder()
        }
        if showsBoxes(state) {
          PhotoChip(s.r("heatmap_label"), icon: "ic_scan").padding(Space.md)
        }
      }
      .frame(height: 260).frame(maxWidth: .infinity)
      .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(s.r("result_photo_open_cd")))
  }

  private func showsBoxes(_ state: ResultState) -> Bool {
    guard state.status == .disease, d.detection?.is_diseased != false,
      let width = d.detection?.image_width, let height = d.detection?.image_height,
      width > 0, height > 0, let regions = d.detection?.regions
    else { return false }
    return !regions.isEmpty
  }

  /// The leaf boxes of Stage 1 in `disease_red`, placed on the centre-cropped photo.
  @ViewBuilder private func leafBoxes(_ image: UIImage, _ state: ResultState) -> some View {
    if showsBoxes(state), let width = d.detection?.image_width,
      let height = d.detection?.image_height, let regions = d.detection?.regions
    {
      GeometryReader { g in
        let source = CGSize(width: CGFloat(width), height: CGFloat(height))
        let scale = max(g.size.width / source.width, g.size.height / source.height)
        let dx = (g.size.width - source.width * scale) / 2
        let dy = (g.size.height - source.height * scale) / 2
        ForEach(regions.indices, id: \.self) { i in
          let r = regions[i]
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(tone("disease_red"), lineWidth: 2)
            .frame(width: CGFloat(r.width) * scale, height: CGFloat(r.height) * scale)
            .position(
              x: dx + (CGFloat(r.x) + CGFloat(r.width) / 2) * scale,
              y: dy + (CGFloat(r.y) + CGFloat(r.height) / 2) * scale)
        }
      }
      .accessibilityHidden(true)
    }
  }

  // MARK: status card

  private func statusTone(_ state: ResultState) -> StatusTone {
    switch state.status {
    case .healthy: return .healthy
    case .uncertainHealthy: return .warning
    case .disease: return .disease
    case .notAPlant, .inconclusive: return .neutral
    }
  }

  private func statusLabel(_ state: ResultState) -> String {
    switch state.status {
    case .healthy: return s.r("status_healthy")
    case .uncertainHealthy: return s.r("status_uncertain_healthy")
    case .disease: return s.r("status_disease")
    case .notAPlant: return s.r("status_not_a_plant")
    case .inconclusive: return s.r("status_inconclusive")
    }
  }

  /// Android names a rejection by its kind, never by the raw class it rejected.
  private func diseaseName(_ state: ResultState) -> String {
    switch state.status {
    case .inconclusive: return s.r("inconclusive_diagnosis_name")
    case .notAPlant: return s.r("not_a_plant_diagnosis_name")
    case .healthy, .uncertainHealthy, .disease: return d.title(s.russian)
    }
  }

  @ViewBuilder private func statusIcon(_ state: ResultState) -> some View {
    switch state.status {
    case .healthy: Icon("ic_healthy", size: 40)
    case .uncertainHealthy:
      Icon("ic_warning", size: 40, tinted: true).foregroundStyle(tone("warning_amber"))
    case .disease: Icon("ic_disease", size: 40, tinted: true).foregroundStyle(tone("disease_red"))
    case .notAPlant, .inconclusive:
      Icon("ic_warning", size: 40, tinted: true).foregroundStyle(tone("neutral_blue"))
    }
  }

  private func statusCard(_ state: ResultState) -> some View {
    let status = statusTone(state)
    return VStack(alignment: .leading, spacing: 0) {
      AdaptiveRow(spacing: Space.md) {
        statusIcon(state)
        VStack(alignment: .leading, spacing: Space.xxs) {
          Text(statusLabel(state).uppercased()).appFont(size: 13, weight: .medium)
            .tracking(0.6).foregroundStyle(status.strong)
          // Preserve the full diagnosis even with large text and long translated names.
          HStack(alignment: .center, spacing: Space.xs) {
            Text(diseaseName(state)).appFont(size: 18, weight: .medium).tracking(-0.18)
              .foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("verdict")
            if !state.rejected {
              Button {
                appearance = true
              } label: {
                // `bg_disease_appearance_button`: a 16pt ring in ink around the small mark.
                // The row keeps the ring's own 16pt, so it cannot push the name down; the
                // touch area reaches 14pt past it on every side.
                Icon("ic_question", size: 26).foregroundStyle(ink)
                  .frame(width: 16, height: 16)
                  .overlay(Circle().strokeBorder(ink, lineWidth: 1.5))
                  .contentShape(Rectangle().inset(by: -14))
              }
              .buttonStyle(.plain)
              .offset(y: -1)
              .accessibilityLabel(Text(s.r("example_photos_label")))
              .accessibilityIdentifier("appearance")
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if state.showsConfidence, d.confidence != nil {
        HStack {
          Text(s.r("confidence_label")).appFont(.body).foregroundStyle(ink)
          Spacer()
          Text(s.r("confidence_format", d.percent)).appFont(.bodyMedium)
            .foregroundStyle(tone("primary"))
        }
        .padding(.top, Space.md)
        ResultBar(value: Double(max(0, min(1, d.confidence ?? 0))), height: 8)
          .padding(.top, Space.sm)
      }
      Text(s.relativeTime(scan.date)).appFont(.bodySmall).foregroundStyle(ink)
        .padding(.top, Space.sm)
      if let advisory = state.advisory { advisoryView(advisory).padding(.top, Space.md) }
      recheck(state)
    }
    .padding(Space.lg).frame(maxWidth: .infinity, alignment: .leading)
    .background(status.fill, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline)
    )
  }

  private func advisoryView(_ advisory: ResultState.Advisory) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(spacing: Space.sm) {
        // In ink, as on Android: the card keeps its verdict colour under the advice.
        Icon("ic_warning", size: 20, tinted: true).foregroundStyle(ink)
        Text(
          advisory == .veryLow
            ? s.r("warning_very_low_confidence_title") : s.r("warning_low_confidence_title")
        )
        .appFont(.bodyMedium).foregroundStyle(ink)
      }
      Text(s.r("inline_confidence_retake")).appFont(.bodySmall).foregroundStyle(ink)
    }
    .accessibilityElement(children: .combine)
  }

  // MARK: rechecks

  @ViewBuilder private func recheck(_ state: ResultState) -> some View {
    if state.offersFrontier {
      VStack(alignment: .leading, spacing: Space.xs) {
        Button {
          recheck(family: "frontier")
        } label: {
          HStack(spacing: Space.sm) {
            Icon("ic_scan", size: 18, tinted: true)
            Text(s.r("frontier_recheck")).appFont(.bodyMedium)
          }
          .foregroundStyle(ink)
          .frame(minHeight: 48)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!s.frontier || s.busy)
        .accessibilityIdentifier("frontier")
        if !s.frontier {
          Text(s.r("frontier_recheck_unavailable")).appFont(.caption).foregroundStyle(ink)
            .accessibilityIdentifier("frontierUnavailable")
        }
        busyRow
      }
      .padding(.top, Space.sm)
    }
  }

  @ViewBuilder private var busyRow: some View {
    if s.busy {
      HStack(spacing: Space.sm) {
        ProgressView().tint(tone("primary"))
        Text(ResultCopy.rechecking(s)).appFont(.bodySmall).foregroundStyle(ink)
      }
    }
  }

  private func recheck(family: String) {
    guard let data = try? Data(contentsOf: s.photo(scan)) else {
      toast = s.r("image_load_error")
      return
    }
    problem = nil
    retry = { recheck(family: family) }
    Task {
      do {
        try await s.runScan(data, family: family, allowFallback: false, replacing: scan)
      } catch is Store.GardenSaveFailure {
        return
      } catch {
        problem = session.problem(error, family == "frontier" ? .frontier : .analysis)
      }
    }
  }

  // MARK: cards

  private func description(_ state: ResultState) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.r("description_label")).appFont(.title).foregroundStyle(ink)
      Text(
        state.status == .notAPlant
          ? s.r("not_a_plant_result_body") : s.r("inconclusive_result_body")
      )
      .appFont(.body).foregroundStyle(ink)
    }
    .surfaceCard()
  }

  private func warningCard(_ notice: ResultState.Notice) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      HStack(alignment: .top, spacing: Space.sm) {
        Icon("ic_warning", size: 20, tinted: true).foregroundStyle(tone("warning_amber"))
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(warningTitle(notice)).appFont(.bodyMedium).foregroundStyle(tone("warning_amber"))
          Text(warningBody(notice)).appFont(.bodySmall).foregroundStyle(tone("warning_amber"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if notice == .offline {
        Button {
          recheck(family: "gamma")
        } label: {
          HStack(spacing: Space.sm) {
            Icon("ic_scan", size: 18, tinted: true)
            Text(s.r("improve_online")).appFont(.bodyMedium)
          }
          .foregroundStyle(tone("warning_amber"))
          .frame(minHeight: 48)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(s.busy)
        .accessibilityIdentifier("improve")
        busyRow
      }
    }
    .statusPanel(.warning)
  }

  private func warningTitle(_ notice: ResultState.Notice) -> String {
    switch notice {
    case .offline: return s.r("warning_offline_scan_title")
    case .blurry: return s.r("warning_blurry_image_title")
    case .ood: return s.r("warning_nap_ood_gated_title")
    case .uncertainSuspected: return s.r("warning_uncertain_healthy_title")
    case .suspected: return s.r("warning_disease_suspected_title")
    case .uncertainHealthy: return s.r("warning_uncertain_healthy_title")
    case .viralVariegation: return s.r("warning_viral_variegation_title")
    }
  }

  private func warningBody(_ notice: ResultState.Notice) -> String {
    switch notice {
    case .offline: return s.r("warning_offline_scan")
    case .blurry: return s.r("warning_blurry_image")
    case .ood: return s.r("warning_nap_ood_gated")
    case .uncertainSuspected(let key):
      return s.r("warning_uncertain_healthy_suspected", ResultCopy.className(key, s.russian))
    case .suspected(let key):
      return s.r("warning_disease_suspected", ResultCopy.className(key, s.russian))
    case .uncertainHealthy: return s.r("warning_uncertain_healthy")
    case .viralVariegation: return s.r("warning_viral_variegation")
    }
  }

  /// The doctor and the community, side by side. Offline scans have no server scan to post.
  private var actionRow: some View {
    AdaptiveRow {
      Button {
        doctor = true
      } label: {
        ButtonLabel(s.r("doctor_open_cta"), icon: "ic_doctor_chat")
          .multilineTextAlignment(.center)
      }
      .appButton(.tonal, fullWidth: true)
      .accessibilityIdentifier("askDoctor")
      if d.scan_id != nil, !d.offline {
        ShareScanButton(scan: scan)
      }
    }
  }

  private var careCard: some View {
    CarePlanCard(
      cure: true, phase: carePhase, species: speciesDisplay,
      retry: { Task { await loadPlan(force: true) } },
      applyToReminders: current.plantID == nil ? nil : { applyToReminders($0) })
  }

  private var carePhase: CarePlanCard.Phase {
    if d.offline {
      if let key = ResultVerdict.classKey(d), let card = AndroidContent.bundled?.cards[key] {
        return .plan(ScanCarePlan(offline: card, key: key, russian: s.russian), offline: true)
      }
      return .failed(nil)
    }
    if let plan { return .plan(plan, offline: false) }
    if planFailed { return .failed(planLimit) }
    return .loading
  }

  /// The species the plan is for, as the card names it: the garden plant's, else the scan's.
  private var speciesDisplay: String? {
    if let id = current.plantID, let plant = s.garden.plants.first(where: { $0.id == id }) {
      let name = plant.species.trimmingCharacters(in: .whitespacesAndNewlines)
      if !name.isEmpty { return name }
    }
    let common = d.species?.best?.common_name?.trimmingCharacters(in: .whitespacesAndNewlines)
    if !s.russian, let common, !common.isEmpty { return common }
    return ResultState.speciesName(d)
  }

  private var planSpecies: String? {
    if let id = current.plantID, let plant = s.garden.plants.first(where: { $0.id == id }) {
      let query = plant.speciesQuery
      if !query.isEmpty { return query }
    }
    return ResultState.speciesName(d)
  }

  private func applyToReminders(_ plan: ScanCarePlan) {
    guard let id = current.plantID else { return }
    let content = CarePlanContent(plan)
    let saved = s.update { g in
      guard let i = g.plants.firstIndex(where: { $0.id == id }) else { return }
      if case .days(let days) = content.watering, days > 0 {
        g.plants[i].interval = days
        g.plants[i].wateringReminder = true
      }
      if content.fertiliseWeeks > 0 {
        g.plants[i].fertilizeInterval = content.fertiliseWeeks * 7
        g.plants[i].feedingReminder = true
      }
    }
    if saved {
      s.scheduleCare(id)
      toast = s.r("care_plan_reminders_applied")
    }
  }

  private func alternatives(_ state: ResultState) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(s.r("why_this_diagnosis")).appFont(.title).foregroundStyle(ink)
      Text(s.r("alternatives_subtitle")).appFont(.bodySmall).foregroundStyle(ink)
        .padding(.top, Space.xs)
      ForEach(Array(state.alternatives.enumerated()), id: \.element.key) { index, row in
        let main = index == 0
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack {
            Text(ResultCopy.className(row.key, s.russian))
              .appFont(size: main ? 14 : 13, weight: main ? .bold : .regular)
              .foregroundStyle(ink)
              .frame(maxWidth: .infinity, alignment: .leading)
            Text(s.r("confidence_format", row.percent))
              .appFont(size: main ? 14 : 13, weight: main ? .bold : .regular)
              .foregroundStyle(main ? tone("primary") : ink)
          }
          ResultBar(
            value: Double(max(0, min(1, row.probability))), height: main ? 8 : 6,
            fill: main ? tone("primary") : tone("primary_light"))
        }
        .padding(.top, Space.md)
        .accessibilityElement(children: .combine)
      }
    }
    .surfaceCard()
  }

  // MARK: bottom bar

  private func bottomActions(_ state: ResultState) -> some View {
    ActionBar {
      if state.canAssign {
        Button {
          attach = true
        } label: {
          ButtonLabel(
            current.plantID == nil ? s.r("add_to_garden") : s.r("added_to_garden"),
            icon: "ic_garden"
          )
          .frame(maxWidth: .infinity, minHeight: 44)
        }
        .glassButton(prominent: true)
        .accessibilityIdentifier("assign")
      }
      Button {
        dismiss()
        s.tab = 2
      } label: {
        // Beside "Add to garden" it keeps its own width; alone it fills the bar.
        Text(s.r("new_scan")).fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
          .frame(maxWidth: state.canAssign ? nil : .infinity)
      }
      .glassButton(prominent: !state.canAssign)
      .accessibilityIdentifier("newScan")
      if state.showsShare {
        ShareLink(item: s.photo(scan), message: Text(ShareText.make(d, russian: s.russian))) {
          Icon("ic_share", size: 22).frame(width: 44, height: 44)
        }
        .glassButton()
        .accessibilityLabel(Text(s.r("share")))
      }
    }
  }

  // MARK: data

  private func loadPlan(force: Bool = false) async {
    guard state.showsCare, !d.offline, !s.demo, plan == nil, !planLoading || force,
      let key = ResultVerdict.classKey(d)
    else { return }
    planLoading = true
    planFailed = false
    planLimit = nil
    defer { planLoading = false }
    do {
      let reply: ScanCarePlan = try await API.fetch(
        ScanRequests.carePlan(
          disease: key, species: planSpecies, locale: s.locale,
          season: Hemisphere.carePlanSeason()))
      if reply.available == false { planFailed = true } else { plan = reply }
    } catch {
      planFailed = true
      if case APIError.quota = error {
        planLimit = session.problem(error, .carePlan).title(s)
        s.report(error)
      }
    }
  }
}

/// A Material linear progress bar: a rounded track in `surface_variant` (or `primary_light`
/// behind the confidence) and the filled part.
struct ResultBar: View {
  let value: Double
  var height: CGFloat = 8
  var fill: Color = tone("primary")
  var track: Color = tone("surface_variant")

  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(track)
        Capsule().fill(fill).frame(width: max(0, min(1, value)) * g.size.width)
      }
    }
    .frame(height: height)
    .accessibilityHidden(true)
  }
}
