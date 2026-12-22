import SwiftUI
import UniformTypeIdentifiers

extension Store {
  func leafTitle(_ verdict: Diagnosis?, certain: Bool) -> String {
    guard let verdict else { return r("live_scan_result_uncertain") }
    if !certain && verdict.is_healthy == true { return r("status_uncertain_healthy") }
    let title = verdict.title(russian)
    return certain ? title : r("live_scan_not_certain", title)
  }

  func leafShare(_ count: Int, of total: Int) -> String {
    rq("live_scan_leaf_share", total, count, total)
  }

  func unresolvedLeaves(_ count: Int) -> String {
    let name = "live_scan_unresolved"
    if AndroidStrings.bundled?.hasPlural(name) == true { return rq(name, count) }
    if count == 1 { return t("Could not judge one leaf.", "Не удалось оценить один лист.") }
    let noun = count < 5 ? "листа" : "листьев"
    return t("Could not judge \(count) leaves.", "Не удалось оценить \(count) \(noun).")
  }

  func leafReason(_ row: LeafAnswer) -> String? {
    guard !row.certain else { return nil }
    guard let response = row.response, response.available != false else { return r("live_scan_unknown_reason") }
    if response.reason != nil { return response.title(russian) }
    if row.answer == nil { return r("live_scan_unconfirmed") }
    if response.warnings?.isEmpty == false { return r("live_scan_warning") }
    if (response.prediction_set?.classes?.count ?? 0) > 1 { return r("live_scan_ambiguous") }
    return r("live_scan_likely")
  }

  func leafText(_ record: LeafRecord) -> String {
    let v = record.summary
    var lines = [r("live_scan_badge"), leafTitle(v.main?.answer, certain: v.main?.certain == true)]
    if let species = record.species { lines.append(species) }
    if v.main != nil { lines.append(leafShare(v.share, of: v.checked)) }
    lines.append(r("live_scan_checked_leaves"))
    for (i, row) in record.rows.enumerated() {
      let name = row.answer == nil ? r("live_scan_could_not_judge") : leafTitle(row.answer, certain: row.certain)
      lines.append(r("live_scan_leaf", i + 1, name))
    }
    if let d = v.main?.answer {
      for step in (russian ? d.treatment_ru : d.treatment) ?? [] { lines.append(step) }
    } else { lines.append(r("live_scan_retake")) }
    return lines.joined(separator: "\n")
  }
}

struct LeafResultPage: View {
  @EnvironmentObject private var s: Store
  @EnvironmentObject private var session: Session
  @ObservedObject private var network = ScannerConnectivity.shared
  @Environment(\.scenePhase) private var phase
  let record: LeafRecord
  var again: (() -> Void)? = nil
  var saved = true
  let close: () -> Void
  @State private var deleting = false
  @State private var admin = false
  @State private var report: LeafReport?
  @State private var open: Int?
  @State private var appearance: LeafAnswer?
  @State private var photoOpen = false
  @State private var message: String?

  private var allowed: Bool { admin && (session.leafDemo || (session.signedIn && network.online)) }

  var body: some View {
    let rows = record.rows
    let summary = LeafSummary(rows)
    ScrollView {
      VStack(alignment: .leading, spacing: Space.md) {
        if let data = record.overview ?? record.photos.first?.jpeg {
          LeafPicture(data: data, boxes: record.overview == nil ? [] : record.outlines, color: .white)
            .onTapGesture { photoOpen = true }
        }
        status(summary)
        if !summary.diseases.isEmpty {
          VStack(alignment: .leading, spacing: Space.md) {
            Text(s.r("live_scan_diseases_found")).appFont(.title)
            ForEach(summary.diseases) { item in
              Button { appearance = item.best } label: {
                LeafRowView(row: item.best, detail: s.r("live_scan_finding_detail",
                  s.leafShare(item.count, of: summary.checked), Int((item.mean * 100).rounded())))
              }.buttonStyle(.plain)
            }
          }.card()
        }
        if let name = record.species {
          SpeciesInfoCard(name: name, common: record.common)
        } else if record.overview != nil && !s.demo {
          Text(s.r("live_scan_plant_failed")).appFont(.body)
        }
        if let d = summary.main?.answer { LeafCare(d: d) } else { LeafSymptoms() }
        VStack(alignment: .leading, spacing: Space.md) {
          Text(s.r("live_scan_checked_leaves")).appFont(.title)
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            Button { open = index } label: {
              LeafRowView(row: row, detail: s.leafReason(row) ?? s.r("confidence_format", row.answer?.percent ?? 0))
            }.buttonStyle(.plain).accessibilityIdentifier("liveLeaf\(index)")
          }
        }.card()
      }.padding(.horizontal, Space.gutter).padding(.bottom, Space.xl2).foregroundStyle(ink)
    }
    .pageTitle(s.r("live_scan_badge"))
    .toolbar {
      if saved {
        ToolbarItem(placement: .topBarLeading) {
          Button { deleting = true } label: { Icon("ic_delete", size: 22) }
            .accessibilityLabel(s.r("delete_scan")).accessibilityIdentifier("liveDelete")
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button(ResultCopy.done(s), action: close).accessibilityIdentifier("liveDone")
      }
    }
    .alert(s.r("delete_scan"), isPresented: $deleting) {
      Button(s.r("cancel"), role: .cancel) {}
      Button(s.r("delete"), role: .destructive) {
        Task {
          do {
            try await s.leafArchive.delete(record.id)
            close()
          } catch { message = s.t("Could not delete the live scan", "Не удалось удалить живой скан") }
        }
      }
    } message: { Text(s.r("delete_scan_confirm")) }
    .bottomBar {
      ActionBar {
        if let again {
          Button(s.r("live_scan_new_scan"), action: again).glassButton(prominent: true)
        }
        ShareLink(item: s.leafText(record)) {
          Icon("ic_share", size: 22).frame(width: 44, height: 44)
        }.glassButton().accessibilityLabel(s.r("share")).accessibilityIdentifier("liveShare")
        if allowed {
          Button("JSON") { Task { await export() } }.glassButton()
            .accessibilityLabel(s.r("live_scan_share")).accessibilityIdentifier("liveJSON")
        }
      }
    }
    .task(id: phase == .active && network.online ? session.member?.actorID ?? "guest" : "") {
      admin = false
      if phase == .active { admin = await session.leafAdmin() }
    }
    .onChange(of: session.member?.actorID) { _, _ in report = nil; admin = false }
    .sheet(item: $report) { item in
      if allowed { LeafReportSheet(data: item.data) }
    }
    .sheet(item: $appearance) { item in
      if let d = item.answer {
        ResultAppearance(classKey: d.class_name, name: s.leafTitle(d, certain: item.certain),
                         description: (s.russian ? d.description_ru : d.description) ?? "")
      }
    }
    .fullScreenCover(isPresented: $photoOpen) {
      if let data = record.overview ?? record.photos.first?.jpeg, let image = UIImage(data: data) {
        PhotoViewer(image: image)
      }
    }
    .navigationDestination(item: $open) { index in LeafDetail(rows: rows, index: index) }
    .snackbar($message)
  }

  private func export() async {
    guard allowed, await session.leafAdmin() else { admin = false; return }
    // Construct the attachment only after a fresh role check. Never serialize the record.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(record.metrics) else { message = s.r("live_scan_share_error"); return }
    report = LeafReport(data: data)
  }

  private func status(_ v: LeafSummary) -> some View {
    let certain = v.main?.certain == true
    let style: StatusTone = !certain ? .warning : v.main?.healthy == true ? .healthy : .disease
    return VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.leafTitle(v.main?.answer, certain: certain)).appFont(.headline)
      if let main = v.main {
        Text(s.r(main.healthy ? "live_scan_row_healthy" : "live_scan_row_affected")).appFont(.bodyMedium)
        Text(s.leafShare(v.share, of: v.checked)).appFont(.title)
        ResultBar(value: Double(v.share) / Double(max(1, v.checked)), fill: style.strong)
        if !certain { Text(s.r("live_scan_likely")).appFont(.body) }
      } else {
        Text(s.liveText("live_scan_retake_plant", "Scan the plant again up close and in good light.",
                        "Снимите растение ещё раз вблизи при хорошем освещении.")).appFont(.body)
      }
      if v.unresolved > 0 {
        Text(s.unresolvedLeaves(v.unresolved)).appFont(.body)
      }
      Text(record.date, style: .date).appFont(.caption)
    }.frame(maxWidth: .infinity, alignment: .leading).statusPanel(style).accessibilityIdentifier("liveVerdict")
  }
}

private struct LeafReport: Identifiable {
  let id = UUID()
  let data: Data
}

private struct LeafReportSheet: UIViewControllerRepresentable {
  let data: Data
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let provider = NSItemProvider()
    provider.suggestedName = "live-scan.json"
    provider.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .all) { completion in
      completion(data, nil)
      return nil
    }
    return UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: [provider]))
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct LeafPicture: View {
  let data: Data
  let boxes: [LiveBox]
  let color: Color
  var body: some View {
    if let image = UIImage(data: data) {
      Image(uiImage: image).resizable().scaledToFit()
        .overlay {
          Canvas { context, size in
            for b in boxes where b.valid {
              let rect = CGRect(x: CGFloat(b.left) * size.width, y: CGFloat(b.top) * size.height,
                                width: CGFloat(b.width) * size.width, height: CGFloat(b.height) * size.height)
              context.stroke(Path(roundedRect: rect, cornerRadius: 8), with: .color(color), lineWidth: 2)
            }
          }
        }.clipShape(RoundedRectangle(cornerRadius: Radius.lg))
    }
  }
}

private struct LeafRowView: View {
  @EnvironmentObject var s: Store
  let row: LeafAnswer
  let detail: String
  var body: some View {
    HStack(spacing: Space.md) {
      if let image = LeafThumbnail.image(row.photo.jpeg, size: 144) {
        Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
          .clipShape(RoundedRectangle(cornerRadius: Radius.small))
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(row.answer == nil ? s.r("live_scan_could_not_judge") : s.leafTitle(row.answer, certain: row.certain))
          .appFont(.bodyMedium)
        Text(detail).appFont(.bodySmall)
      }
      Spacer()
      Image(systemName: "chevron.right")
    }.foregroundStyle(ink).contentShape(Rectangle())
  }
}

private struct LeafSymptoms: View {
  @EnvironmentObject var s: Store
  var body: some View {
    if let content = AndroidContent.bundled {
      NavigationLink { Symptoms(content: content) } label: {
        ButtonLabel(s.r("symptom_checker_entry_title"), icon: "ic_care")
      }.appButton(.tonal, fullWidth: true)
    }
  }
}

private struct LeafCare: View {
  @EnvironmentObject var s: Store
  let d: Diagnosis
  var body: some View {
    if let key = d.class_name, let card = AndroidContent.bundled?.cards[key] {
      Text(s.r("live_scan_basic_plan")).appFont(.caption)
      CarePlanCard(cure: true, phase: .plan(ScanCarePlan(offline: card, key: key, russian: s.russian), offline: true))
    }
    steps(s.r("symptom_treatment_label"), s.russian ? d.treatment_ru : d.treatment)
    steps(s.r("symptom_prevention_label"), s.russian ? d.prevention_ru : d.prevention)
  }

  @ViewBuilder private func steps(_ title: String, _ steps: [String]?) -> some View {
    if let steps, !steps.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(title).appFont(.title)
        ForEach(steps.indices, id: \.self) { i in Text(steps[i]).appFont(.body) }
      }.frame(maxWidth: .infinity, alignment: .leading).card()
    }
  }
}

private struct LeafDetail: View {
  @EnvironmentObject var s: Store
  let rows: [LeafAnswer]
  @State var index: Int
  @State private var zoom = false

  var body: some View {
    let row = rows[index]
    let status: StatusTone = !row.certain ? .warning : row.healthy ? .healthy : .disease
    ScrollView {
      VStack(alignment: .leading, spacing: Space.md) {
        LeafPicture(data: row.photo.jpeg, boxes: [row.photo.target], color: status.strong)
          .onTapGesture { zoom = true }
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(s.leafTitle(row.answer, certain: row.certain)).appFont(.headline)
          if let reason = s.leafReason(row) { Text(reason).appFont(.body) }
          if let d = row.answer {
            Text(s.r("confidence_format", d.percent)).appFont(.title)
            ResultBar(value: Double(row.confidence), fill: status.strong)
          }
          if let model = row.response?.family, model == "gamma" || model == "frontier" {
            Text(s.r("live_scan_model", model.capitalized)).appFont(.bodyMedium)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).statusPanel(status)
        if let d = row.answer {
          if let notice = ResultState.notice(d) { warning(notice) }
          Text((s.russian ? d.description_ru : d.description) ?? "").appFont(.body)
          LeafCare(d: d)
          let alternatives = ResultState.alternatives(d)
          if !alternatives.isEmpty {
            VStack(alignment: .leading, spacing: Space.sm) {
              Text(s.r("why_this_diagnosis")).appFont(.title)
              ForEach(alternatives, id: \.key) { item in
                Text(ResultCopy.className(item.key, s.russian) + " " + s.r("confidence_format", item.percent))
                  .appFont(.bodyMedium)
                ResultBar(value: Double(item.probability))
              }
            }.card()
          }
        } else {
          Text(s.r("live_scan_retake")).appFont(.body)
          LeafSymptoms()
        }
      }.padding(Space.gutter).foregroundStyle(ink)
    }.id(index)
    .pageTitle(s.r("live_scan_leaf_position", index + 1, rows.count))
    .bottomBar {
      ActionBar {
        if index > 0 { Button(s.r("live_scan_previous")) { index -= 1 }.glassButton() }
        if index + 1 < rows.count {
          Button(s.r("live_scan_next")) { index += 1 }.glassButton(prominent: true)
            .accessibilityIdentifier("liveNext")
        }
      }
    }
    .fullScreenCover(isPresented: $zoom) {
      if let image = UIImage(data: row.photo.jpeg) { PhotoViewer(image: image) }
    }
  }

  private func warning(_ notice: ResultState.Notice) -> some View {
    let label: String
    switch notice {
    case .suspected(let key), .uncertainSuspected(let key): label = ResultCopy.className(key, s.russian)
    default: label = ""
    }
    let copy = ResultCopy.notice(notice, label: label)
    return VStack(alignment: .leading, spacing: Space.sm) {
      Text(copy.title(s.russian)).appFont(.bodyMedium)
      Text(copy.body(s.russian)).appFont(.body)
    }.statusPanel(.warning)
  }
}
