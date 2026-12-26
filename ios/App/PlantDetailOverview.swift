import SwiftUI

// The plant screen's Overview tab (PlantDetailActivity.render): the health card, the
// treatment plan, "Add observation", the progression card, the guide link, then the history
// (the scan timeline and the journal, PlantHistory.swift). The lunar calendar has its own
// tab. The cards follow DetailExtraCardsController.

struct PlantOverviewTab: View {
  @EnvironmentObject var s: Store
  let plant: Plant
  var addObservation: () -> Void
  @Binding var message: String?
  /// Opens the photo viewer on a timeline photo.
  var open: ([String], Int) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      PlantHealthCard(plantID: plant.id)
      if let course = plant.treatment {
        PlantTreatmentCard(plantID: plant.id, course: course)
      }
      Button(action: addObservation) {
        Text(s.r("add_observation")).appFont(size: TextSize.bodySmall, weight: .medium)
          .foregroundStyle(leaf)
          .padding(.vertical, Space.xs)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("addObservation")
      PlantProgressionCard(plantID: plant.id)
      guideLink
      PlantHistorySection(plant: plant, message: $message, open: open)
        .padding(.top, Space.lg)
    }
  }

  /// buildGuideLink: only when the latest reading has a guide article.
  @ViewBuilder private var guideLink: some View {
    if let scan = s.garden.latestReading(of: plant.id),
      let key = PlantDetailRules.guideClass(scan.result.class_name),
      let topic = GuideTopics.topic(forClass: key)
    {
      let verdict =
        (s.russian ? scan.result.disease_name_ru : scan.result.disease_name)
        ?? scan.result.disease_name ?? key
      NavigationLink {
        GuideTopicView(topic: topic)
      } label: {
        PlantEntryCard(
          icon: "ic_care", title: s.r("guide_link_title"),
          subtitle: s.r("guide_link_subtitle", verdict))
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("plantGuideLink")
    }
  }
}

/// detail_entry_card: a 42pt circle with the icon in `primary`, the title (15 medium) over
/// a 12 bold caption, and a chevron. Radius 18, hairline stroke.
struct PlantEntryCard: View {
  let icon: String
  let title: String
  let subtitle: String

  var body: some View {
    HStack(spacing: 10) {
      IconBadge(icon: icon, size: 42, iconSize: 23)
      VStack(alignment: .leading, spacing: Space.xxs) {
        Text(title).appFont(size: 15, weight: .medium).foregroundStyle(ink)
        Text(subtitle).appFont(.caption).foregroundStyle(ink)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Icon("ic_chevron_right", size: 22).foregroundStyle(mutedInk)
    }
    .padding(.horizontal, 14).padding(.vertical, Space.md)
    .background(tone("surface"), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(tone("card_stroke"), lineWidth: Stroke.hairline))
    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}

/// buildHealthCard: the heart in a circle tinted by status, "Health" and the score, the
/// change over the compared days, and the score history. Without a score it asks for more
/// scans instead of drawing a flat line.
struct PlantHealthCard: View {
  @EnvironmentObject var s: Store
  let plantID: UUID

  var body: some View {
    let health = s.garden.health(plantID)
    let status = gardenHealthTone(health.status)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Space.md) {
        IconBadge(
          icon: "ic_heart", size: 36, iconSize: 20,
          tint: health.status == .unknown ? leaf : status)
        Text(s.r("plant_health_title")).appFont(size: TextSize.titleSmall, weight: .bold)
          .foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        if let score = health.score {
          Text("\(score)%").appFont(size: TextSize.headline, weight: .medium).foregroundStyle(status)
            .accessibilityLabel(
              Text(s.healthLabel(health, scanCount: s.garden.readings(of: plantID).count) + ", \(score)%"))
        }
      }
      if health.score == nil {
        Text(s.rq("plant_health_need_recent_scans", Health.minReadings))
          .appFont(.body).foregroundStyle(ink).padding(.top, Space.sm)
      } else {
        if let delta = health.delta, let days = health.deltaDays, let trend = health.trend {
          Text(s.rq("plant_health_delta_days", days, (delta >= 0 ? "+" : "") + "\(delta)%", days))
            .appFont(.caption).foregroundStyle(Self.trendTone(trend))
            .padding(.horizontal, 10).padding(.vertical, Space.xs)
            .background(tone("surface_variant"), in: Capsule())
            .padding(.top, Space.sm)
        }
        PlantSparkline(
          values: health.series.map { min(1, max(0, Double($0) / 100)) },
          color: health.trend.map(Self.trendTone) ?? leaf
        )
        .frame(height: 64).padding(.top, Space.md)
      }
    }
    .plantDetailCard()
  }

  static func trendTone(_ trend: Health.Trend) -> Color {
    switch trend {
    case .improving: return tone("healthy_green")
    case .declining: return tone("disease_red")
    case .stable: return tone("neutral_blue")
    }
  }
}

/// A line through values between 0 and 1, oldest to newest, with a soft fill under it.
struct PlantSparkline: View {
  let values: [Double]
  var color: Color = leaf

  var body: some View {
    GeometryReader { geo in
      let points = Self.points(values, in: geo.size)
      ZStack {
        if points.count >= 2 {
          Path { path in
            path.move(to: CGPoint(x: points[0].x, y: geo.size.height))
            for point in points { path.addLine(to: point) }
            path.addLine(to: CGPoint(x: points[points.count - 1].x, y: geo.size.height))
            path.closeSubpath()
          }
          .fill(color.opacity(0.12))
          Path { path in
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
          }
          .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        if let last = points.last {
          Circle().fill(color).frame(width: 7, height: 7).position(last)
        }
      }
    }
    .accessibilityHidden(true)
  }

  static func points(_ values: [Double], in size: CGSize) -> [CGPoint] {
    guard !values.isEmpty else { return [] }
    let inset: CGFloat = 4
    let height = max(1, size.height - inset * 2)
    let step = values.count > 1 ? (size.width - inset * 2) / CGFloat(values.count - 1) : 0
    return values.enumerated().map { i, value in
      CGPoint(
        x: inset + CGFloat(i) * step,
        y: inset + height * (1 - CGFloat(min(1, max(0, value)))))
    }
  }
}

/// buildTreatmentPlanCard: the open course with its disease, "Step 2 of 5" and the step
/// rows, or the finished line.
struct PlantTreatmentCard: View {
  @EnvironmentObject var s: Store
  let plantID: UUID
  let course: Treatment

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if course.active {
        Text(s.r("treatment_plan_current")).appFont(size: 15, weight: .medium).foregroundStyle(ink)
          .accessibilityAddTraits(.isHeader)
        if let disease {
          Text(disease).appFont(.body).foregroundStyle(ink).padding(.top, Space.xxs)
        }
        Text(
          s.r(
            "treatment_step_of", (course.currentIndex ?? max(0, course.steps.count - 1)) + 1,
            course.steps.count)
        )
        .appFont(.caption).foregroundStyle(ink).padding(.top, Space.xs)
        VStack(alignment: .leading, spacing: 10) {
          ForEach(course.steps) { step in TreatmentRow(plantID: plantID, step: step) }
        }
        .padding(.top, Space.sm)
      } else {
        Text(s.r("treatment_finished", course.doneCount, course.steps.count))
          .appFont(.body).foregroundStyle(ink)
      }
    }
    .plantDetailCard()
  }

  /// The disease of the scan the course came from, in the reader's language.
  private var disease: String? {
    guard let scan = s.garden.scans.first(where: { $0.id == course.source }) else { return nil }
    let result = scan.result
    return (s.russian ? result.disease_name_ru : result.disease_name) ?? result.disease_name
  }
}

/// buildProgressionCard: the server's view of how the disease moves across the plant's
/// scans. Hidden with fewer than two readings, in demo mode, on failure and without a line.
struct PlantProgressionCard: View {
  @EnvironmentObject var s: Store
  let plantID: UUID
  @State private var answer: PlantProgression?
  @State private var hidden = false

  var body: some View {
    let readings = s.garden.acceptedScans(of: plantID)
    if readings.count >= 2 && !s.demo && !hidden {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(s.r("progression_title")).appFont(size: 15, weight: .medium).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
          Text(trendText).appFont(.caption).foregroundStyle(trendTone)
            .padding(.horizontal, 10).padding(.vertical, Space.xs)
            .background(tone("surface_variant"), in: Capsule())
        }
        if let line = answer?.sparkline, !line.isEmpty {
          PlantSparkline(values: line, color: trendTone).frame(height: 64).padding(.top, Space.md)
          if let newest = readings.first {
            Text(
              s.r(
                "progression_history_meta", answer?.history_length ?? min(12, readings.count),
                s.relativeDay(newest.date))
            )
            .appFont(.caption).foregroundStyle(ink).padding(.top, Space.sm)
          }
        }
      }
      .plantDetailCard()
      .task(id: readings.map(\.id)) { await load(readings) }
    }
  }

  private var trendText: String {
    guard let answer else { return s.r("progression_loading") }
    switch answer.trend {
    case "improving": return s.r("progression_trend_improving")
    case "worsening": return s.r("progression_trend_worsening")
    case "stable": return s.r("progression_trend_stable")
    default: return s.r("progression_trend_baseline")
    }
  }

  private var trendTone: Color {
    switch answer?.trend {
    case "improving": return tone("healthy_green")
    case "worsening": return tone("disease_red")
    case "stable": return tone("neutral_blue")
    default: return ink
    }
  }

  private func load(_ readings: [Scan]) async {
    guard !s.demo else { return }
    do {
      let request = try API.json(
        "progression", ["history": PlantDetailRules.progressionHistory(readings)])
      let result: PlantProgression = try await API.fetch(request)
      if result.sparkline?.isEmpty ?? true {
        hidden = true
      } else {
        answer = result
      }
    } catch {
      // Android collapses the card on failure: the trend is a nice-to-have.
      hidden = true
    }
  }
}
