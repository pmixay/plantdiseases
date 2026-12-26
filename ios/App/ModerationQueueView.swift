import SwiftUI

// Staff work in one place (Android's `ModerationActivity` + `ModerationController`,
// `activity_moderation`, `item_mod_queue`): reported content, content hidden after reports,
// appeals, paused achievement rewards and, for experts, posts where helpers disagree with a
// confident AI verdict. The chips follow the member's roles; the server checks them again.

struct ModerationQueueView: View {
  @EnvironmentObject var s: Store
  @State private var staff: ModerationStaff?
  @State private var kind: ModerationKind = .reports
  @State private var items: [ModerationQueueItem] = []
  @State private var empty: String?
  @State private var loading = false
  @State private var note: String?
  @State private var route: ForumRoute?
  @State private var removing: ModerationTarget?
  @State private var deciding: String?
  @State private var unfreezing: String?

  var body: some View {
    VStack(spacing: 0) {
      if let staff, staff.isStaff {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.sm) {
            ForEach(staff.queues) { queue in
              FilterChip(title(queue), selected: queue == kind, check: false) {
                guard queue != kind else { return }
                kind = queue
                Task { await load() }
              }
              .accessibilityIdentifier("modQueue.\(queue.rawValue)")
            }
          }
          .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        }
      }
      ZStack {
        ScrollView {
          LazyVStack(spacing: Space.sm) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in row(item) }
          }
          .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
        }
        .refreshable { await load() }
        if let empty {
          Text(empty).appFont(.body).foregroundStyle(ink)
            .multilineTextAlignment(.center).padding(Space.xl)
        } else if loading && items.isEmpty {
          ProgressView().tint(tone("primary"))
        }
      }
      .frame(maxHeight: .infinity)
    }
    .pageTitle(s.r("forum_moderation_tools"))
    .navigationDestination(item: $route) { ForumRouteView(route: $0) }
    .task { await start() }
    .confirmationDialog(
      s.r("mod_pick_reason"), isPresented: presented($removing), titleVisibility: .visible
    ) {
      ForEach(ModerationReasons.codes, id: \.self) { code in
        Button(ModerationText.modReason(code, s) ?? code) {
          guard let target = removing else { return }
          run { try ModerationAPI.act(type: target.type, id: target.id, action: "remove", reason: code) }
        }
      }
      Button(s.r("forum_cancel"), role: .cancel) {}
    }
    .alert(s.r("mod_appeal_decide"), isPresented: presented($deciding)) {
      Button(s.r("mod_appeal_overturn")) {
        if let id = deciding { run { try ModerationAPI.resolveAppeal(id, overturn: true) } }
      }
      Button(s.r("mod_appeal_uphold")) {
        if let id = deciding { run { try ModerationAPI.resolveAppeal(id, overturn: false) } }
      }
      Button(s.r("forum_cancel"), role: .cancel) {}
    }
    .alert(s.r("mod_rewards_review"), isPresented: presented($unfreezing)) {
      Button(s.r("mod_rewards_clear")) {
        if let token = unfreezing { run { try ModerationAPI.rewardFreeze(token, frozen: false) } }
      }
      Button(s.r("mod_rewards_keep"), role: .cancel) {}
    } message: {
      Text(s.r("mod_rewards_review_message"))
    }
    .snackbar($note)
  }

  // MARK: rows (`ModerationActivity.QueueAdapter`)

  @ViewBuilder private func row(_ item: ModerationQueueItem) -> some View {
    let bar = severity(item.severity(in: kind))
    let open: (() -> Void)? = item.post_id.map { post in { route = .post(post) } }
    switch kind {
    case .reports:
      if let target = item.target_id {
        let type = item.target_type ?? "post"
        ModerationCard(
          severity: bar,
          heading: s.r(
            "mod_report_heading", targetLabel(type), item.report_count ?? 0,
            (item.reasons ?? []).map { ModerationText.reason($0, s) }.joined(separator: ", ")),
          excerpt: item.excerpt, meta: meta(item),
          primary: s.r("mod_remove"), runPrimary: { removing = ModerationTarget(type: type, id: target) },
          secondary: s.r("mod_keep"), runSecondary: { keep(type, target) },
          open: open)
      }
    case .hidden:
      if let target = item.target_id {
        let type = item.target_type ?? "post"
        ModerationCard(
          severity: bar, heading: s.r("mod_hidden_heading", targetLabel(type)),
          excerpt: item.excerpt, meta: meta(item),
          primary: s.r("mod_remove"), runPrimary: { removing = ModerationTarget(type: type, id: target) },
          secondary: s.r("mod_restore"), runSecondary: { keep(type, target) },
          open: open)
      }
    case .appeals:
      if let appeal = item.appeal_id {
        let text = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ModerationCard(
          severity: bar,
          heading: s.r(
            "mod_appeal_heading", ModerationText.action(item.action, s),
            item.reason_code.map { ModerationText.reason($0, s) } ?? ""),
          excerpt: text.isEmpty ? s.r("mod_appeal_no_text") : text,
          meta: item.created_at == nil ? "" : s.ago(item.created_at),
          primary: s.r("mod_appeal_decide"), runPrimary: { deciding = appeal },
          open: open)
      }
    case .rewards:
      if let token = item.author_token {
        ModerationCard(
          severity: bar, heading: s.r("mod_rewards_heading", item.nickname ?? ""),
          excerpt: item.reason == "admin"
            ? s.r("mod_rewards_reason_admin") : s.r("mod_rewards_reason_ring"),
          meta: item.created_at == nil ? "" : s.ago(item.created_at),
          primary: s.r("mod_rewards_review"), runPrimary: { unfreezing = token },
          secondary: s.r("mod_view_profile"), runSecondary: { route = .helper(token) },
          open: open)
      }
    case .labels:
      ModerationCard(
        severity: bar,
        heading: s.r(
          "mod_label_heading", s.t(ForumLabels.condition(item.ai_disease)), item.aiPercent),
        excerpt: item.community_label.map {
          s.r("mod_label_community", s.t(ForumLabels.condition($0)))
        } ?? s.r("mod_label_not_helpful", item.ai_not_helpful ?? 0),
        meta: item.title ?? "",
        primary: s.r("mod_label_review"), runPrimary: { open?() })
    }
  }

  private func meta(_ item: ModerationQueueItem) -> String {
    let parts = item.metaParts
    return [parts.nickname, parts.space, parts.state.map { s.r("mod_state", $0) }]
      .compactMap { $0 }.joined(separator: ", ")
  }

  private func severity(_ level: ModerationSeverity) -> Color {
    switch level {
    case .red: return tone("disease_red")
    case .amber: return tone("warning_amber")
    case .blue: return tone("neutral_blue")
    }
  }

  private func targetLabel(_ type: String) -> String {
    type == "answer" ? s.r("mod_target_answer") : s.r("mod_target_post")
  }

  private func title(_ queue: ModerationKind) -> String {
    switch queue {
    case .reports: return s.r("mod_queue_reports")
    case .hidden: return s.r("mod_queue_hidden")
    case .appeals: return s.r("mod_queue_appeals")
    case .rewards: return s.r("mod_queue_rewards")
    case .labels: return s.r("mod_queue_labels")
    }
  }

  private func presented<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
  }

  // MARK: work

  private func keep(_ type: String, _ id: String) {
    run { try ModerationAPI.dismissReports(type: type, id: id) }
  }

  /// `ModerationController.execute`: "Done." and a reload, or the error.
  private func run(_ request: @escaping () throws -> URLRequest) {
    guard !s.demo else { return }
    Task {
      do {
        _ = try await API.send(try request())
        note = s.r("mod_done")
        await load()
      } catch {
        note = s.moderationErrorText(error)
      }
    }
  }

  private func start() async {
    guard staff == nil else { return }
    guard !s.demo else {
      empty = s.r("forum_error_forbidden")
      return
    }
    do {
      let me: ModerationStaff = try await API.fetch(ModerationAPI.me())
      staff = me
      guard me.isStaff, let first = me.firstQueue else {
        empty = s.r("forum_error_forbidden")
        return
      }
      kind = first
      await load()
    } catch {
      if !CommunityFeedModel.cancelled(error) { empty = s.moderationErrorText(error) }
    }
  }

  private func load() async {
    guard let staff, staff.isStaff, !s.demo else { return }
    loading = true
    defer { loading = false }
    do {
      let page: ModerationQueuePage = try await API.fetch(ModerationAPI.queue(kind))
      items = page.items
      empty = page.items.isEmpty ? s.r("mod_queue_empty") : nil
    } catch {
      if !CommunityFeedModel.cancelled(error) {
        items = []
        empty = s.moderationErrorText(error)
      }
    }
  }
}

/// The post or answer a "Remove" waits on while the reason is picked.
struct ModerationTarget: Equatable {
  let type: String
  let id: String
}
