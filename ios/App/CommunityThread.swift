import PhotosUI
import SwiftUI

/// One post and its answers, with every action on them.
@MainActor
final class ForumThreadModel: ObservableObject {
  let id: String
  @Published private(set) var post: ForumPost?
  @Published private(set) var failure: ForumRefusal?
  @Published private(set) var busy = false

  init(id: String) { self.id = id }

  func load() async {
    do {
      post = try await API.fetch(CommunityAPI.post(id))
      failure = nil
    } catch {
      if !CommunityFeedModel.cancelled(error) { failure = ForumRefusal(error) }
    }
  }

  func toggleLike() async -> ForumRefusal? {
    guard let current = post else { return nil }
    let before = current.likeState
    let next = before.toggled()
    post?.likeState = next
    do {
      let reply: ForumLikeReply = try await API.fetch(try CommunityAPI.like(id, next.liked))
      post?.likeState = LikeState(liked: reply.liked, count: reply.like_count)
      return nil
    } catch {
      post?.likeState = before
      return ForumRefusal(error)
    }
  }

  /// Like or "not helpful" on an answer, shown at once and rolled back if refused.
  func react(_ answer: ForumAnswer, _ reaction: String) async -> ForumRefusal? {
    let before = answer.reactionState
    let next = before.tapping(reaction)
    update(answer.id) { $0.reactionState = next }
    do {
      let reply: ForumReactionReply = try await API.fetch(
        try CommunityAPI.react(answer.id, next.mine))
      update(answer.id) {
        $0.reactionState = ReactionState(
          mine: reply.reaction, likes: reply.like_count ?? next.likes,
          notHelpful: reply.not_helpful_count ?? next.notHelpful)
      }
      return nil
    } catch {
      update(answer.id) { $0.reactionState = before }
      return ForumRefusal(error)
    }
  }

  func accept(_ answer: ForumAnswer) async -> ForumRefusal? {
    await perform(try CommunityAPI.accept(id, answer.accepted == true ? nil : answer.id))
  }

  func deletePost() async -> ForumRefusal? {
    await perform(CommunityAPI.deletePost(id), reload: false)
  }

  func deleteAnswer(_ answer: ForumAnswer) async -> ForumRefusal? {
    await perform(CommunityAPI.deleteAnswer(answer.id))
  }

  func report(_ target: ForumTarget, _ reason: ReportReason) async -> ForumRefusal? {
    await perform(try CommunityAPI.report(target, reason), reload: false)
  }

  /// Blocks the author; their posts and answers leave the lists at once.
  func block(_ target: ForumTarget) async -> ForumRefusal? {
    busy = true
    defer { busy = false }
    do {
      let reply: ForumBlockReply = try await API.fetch(try CommunityAPI.block(target))
      CommunityBlocklist.shared.add(author: target.author, block: reply.block_id)
      return nil
    } catch {
      return ForumRefusal(error)
    }
  }

  private func perform(_ request: @autoclosure () throws -> URLRequest, reload: Bool = true) async
    -> ForumRefusal?
  {
    busy = true
    defer { busy = false }
    do {
      try await API.send(try request())
      if reload { await load() }
      return nil
    } catch {
      return ForumRefusal(error)
    }
  }

  private func update(_ answerID: String, _ change: (inout ForumAnswer) -> Void) {
    guard var answers = post?.answers, let i = answers.firstIndex(where: { $0.id == answerID })
    else { return }
    change(&answers[i])
    post?.answers = answers
  }
}

/// The answer being written in the bar under a thread (`PostDetailActivity`'s composer):
/// text, a diagnosis, up to three photos and the answer it replies to. Answers no longer
/// take steps (Android sends none); older answers still show theirs. The draft is kept per
/// post in `ForumDrafts`, so leaving the thread loses nothing.
@MainActor
final class ForumAnswerBarModel: ObservableObject {
  let postID: String
  @Published var draft: AnswerDraft {
    didSet { ForumDrafts.shared.answers[postID] = draft }
  }
  /// The name shown in "Replying to ..." while `draft.parentID` is set.
  @Published var replyName: String?
  @Published private(set) var uploading = 0
  @Published private(set) var sending = false

  init(postID: String) {
    self.postID = postID
    draft = ForumDrafts.shared.answers[postID] ?? AnswerDraft()
  }

  var busy: Bool { sending || uploading > 0 }

  func reply(to answer: ForumAnswer?, name: String?) {
    draft.parentID = answer?.id
    replyName = answer == nil ? nil : name
  }

  /// Nil when the photo was added, else why not.
  func add(_ data: Data) async -> ForumRefusal? {
    guard draft.mediaIDs.count < ForumLimits.answerPhotos else { return nil }
    guard let jpeg = ForumPhotoPrep.prepare(data) else {
      return ForumRefusal(field: .photos, phrase: ForumRefusal.image, key: .image)
    }
    uploading += 1
    defer { uploading -= 1 }
    do {
      let upload: ForumMediaUpload = try await API.fetch(CommunityAPI.uploadMedia(jpeg))
      ForumDrafts.shared.previews[upload.media_id] = jpeg
      draft.mediaIDs.append(upload.media_id)
      return nil
    } catch {
      return ForumRefusal(error)
    }
  }

  func remove(_ id: String) {
    draft.mediaIDs.removeAll { $0 == id }
    ForumDrafts.shared.previews[id] = nil
  }

  /// Nil when the answer was sent, else why not. An empty answer is refused before any
  /// request, as on Android.
  func send() async -> ForumRefusal? {
    if let problem = draft.problems().first {
      let key: ForumErrorKey = problem.value == ForumRefusal.bodyRequired ? .bodyRequired : .generic
      return ForumRefusal(field: problem.key, phrase: problem.value, key: key)
    }
    guard !busy else { return nil }
    sending = true
    defer { sending = false }
    do {
      let _: ForumAnswer = try await API.fetch(try CommunityAPI.answer(postID, draft))
      for id in draft.mediaIDs { ForumDrafts.shared.previews[id] = nil }
      draft = AnswerDraft()
      replyName = nil
      return nil
    } catch {
      return ForumRefusal(error)
    }
  }
}

/// A post's own screen (`activity_forum_post.xml`, `PostDetailActivity`,
/// `PostThreadAdapter`): the post, its answers as a thread, and the answer bar.
struct ForumThreadView: View {
  @EnvironmentObject var s: Store
  @EnvironmentObject var session: Session
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model: ForumThreadModel
  @StateObject private var bar: ForumAnswerBarModel
  @ObservedObject private var blocks = CommunityBlocklist.shared
  @State private var spaces = [ForumSpace]()
  @State private var composer: ThreadComposer?
  @State private var note: String?
  @State private var confirm: ThreadConfirm?
  @State private var reporting: ForumTarget?
  @State private var route: ForumRoute?
  @State private var picked = [PhotosPickerItem]()
  @State private var pickingDiagnosis = false
  @FocusState private var typing: Bool

  init(postID: String) {
    _model = StateObject(wrappedValue: ForumThreadModel(id: postID))
    _bar = StateObject(wrappedValue: ForumAnswerBarModel(postID: postID))
  }

  private var answers: [ForumAnswer] {
    ForumList.answers(model.post?.answers ?? [], blocked: blocks.authors)
  }

  var body: some View {
    content
      .pageTitle(model.post.map { s.forumSpace($0.space, spaces) } ?? "")
      .toolbar { ToolbarItem(placement: .topBarTrailing) { postMenu } }
      .bottomBar { answerBar }
      .snackbar($note)
      .task {
        guard !s.demo else { return }
        await model.load()
        CommunityActivity.shared.markSeen(post: model.id)
        if let reply: ForumSpaces = try? await API.fetch(CommunityAPI.spaces()) {
          spaces = reply.items
        }
      }
      .refreshable {
        guard !s.demo else { return }
        await model.load()
      }
      .onChange(of: session.signedIn) { _, _ in
        guard !s.demo else { return }
        Task { await model.load() }
      }
      .onChange(of: blocks.authors) { _, authors in
        if let token = model.post?.author?.author_token, authors.contains(token) { dismiss() }
      }
      .onChange(of: picked) { _, items in load(items) }
      .sheet(item: $composer) { sheetView($0) }
      .navigationDestination(item: $route) { ForumRouteView(route: $0) }
      .alert(
        "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
        presenting: confirm
      ) { action in
        Button(s.r("forum_cancel"), role: .cancel) {}
        Button(s.r("forum_confirm"), role: .destructive) { run(action) }
      } message: { action in
        Text(action.message(s))
      }
      .confirmationDialog(
        s.r("forum_report"),
        isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } }),
        titleVisibility: .visible, presenting: reporting
      ) { target in
        ForEach(ReportReason.allCases) { reason in
          Button(s.forumReportReason(reason)) { report(target, reason) }
        }
        Button(s.r("forum_cancel"), role: .cancel) {}
      }
      .confirmationDialog(
        s.r("forum_add_diagnosis"), isPresented: $pickingDiagnosis, titleVisibility: .visible
      ) {
        ForEach(ForumLabels.diagnosisKeys, id: \.self) { key in
          Button(s.forumCondition(key)) { bar.draft.diagnosis = key }
        }
        Button(s.r("forum_cancel"), role: .cancel) {}
      }
  }

  @ViewBuilder private var content: some View {
    if let post = model.post {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if let failure = model.failure {
            ErrorNotice(text: s.forumError(failure)) { Task { await model.load() } }
              .padding(Space.gutter)
          }
          ForumPostHeader(
            post: post, spaces: spaces, guest: !session.signedIn, like: like,
            edit: { composer = .edit(post) }, open: { route = $0 })
          ForEach(answers) { answer in
            ForumAnswerRow(
              post: post, answer: answer, guest: !session.signedIn, signedIn: session.signedIn,
              act: { act($0, answer) }, open: { route = $0 })
          }
        }
        .padding(.bottom, Space.lg)
      }
      .scrollDismissesKeyboard(.interactively)
    } else if let failure = model.failure {
      VStack {
        ErrorNotice(text: s.forumError(failure)) { Task { await model.load() } }
      }
      .padding(Space.gutter)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  // MARK: answer bar

  @ViewBuilder private var answerBar: some View {
    if let post = model.post {
      if post.locked == true {
        HStack(spacing: Space.sm) {
          Icon("ic_lock", size: 18).foregroundStyle(tone("on_surface_secondary"))
          Text(s.r("forum_locked_banner")).appFont(.bodyMedium).foregroundStyle(ink)
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
        .frame(maxWidth: .infinity)
        .background(tone("surface_container"))
      } else {
        ForumAnswerBar(
          model: bar, guest: !session.signedIn, picked: $picked, typing: $typing,
          diagnose: { pickingDiagnosis = true }, send: send,
          signIn: {
            Task { _ = await session.requireAccount(.answer) }
          })
      }
    }
  }

  // MARK: post menu

  /// The author edits, updates and deletes; another member reports and blocks; a guest
  /// has no menu (`PostDetailActivity.showPostMenu`).
  @ViewBuilder private var postMenu: some View {
    if let post = model.post, session.signedIn {
      Menu {
        if post.mine {
          if post.postKind != "tip" {
            Button(s.r("forum_post_update")) { composer = .update(post) }
          }
          Button(s.r("forum_delete_post"), role: .destructive) { confirm = .deletePost }
        } else {
          Button(s.r("forum_report")) { reporting = .post(post) }
          Button(s.r("forum_block_author"), role: .destructive) { confirm = .block(.post(post)) }
        }
      } label: {
        Icon("ic_more_horiz", size: 24).foregroundStyle(ink)
      }
      .accessibilityLabel(Text(s.r("forum_more")))
      .accessibilityIdentifier("forumPostMenu")
    }
  }

  // MARK: actions

  private func like() {
    Task {
      guard await session.requireAccount(.like), model.post?.likable == true else { return }
      if let refusal = await model.toggleLike() { note = s.forumError(refusal) }
    }
  }

  private func act(_ action: AnswerAction, _ answer: ForumAnswer) {
    Task {
      let refusal: ForumRefusal?
      switch action {
      case .like, .notHelpful:
        guard await session.requireAccount(.like), !answer.mine else { return }
        refusal = await model.react(answer, action == .like ? "like" : "not_helpful")
      case .reply:
        guard await session.requireAccount(.answer) else { return }
        let name = answer.ai ? s.r("forum_ai_answer_title") : s.forumNickname(answer.author)
        bar.reply(to: answer, name: name)
        typing = true
        return
      case .accept:
        refusal = await model.accept(answer)
      case .delete:
        confirm = .deleteAnswer(answer)
        return
      case .block:
        confirm = .block(.answer(answer))
        return
      case .report:
        reporting = .answer(answer)
        return
      }
      if let refusal { note = s.forumError(refusal) }
    }
  }

  private func report(_ target: ForumTarget, _ reason: ReportReason) {
    Task {
      guard await session.requireAccount(.general) else { return }
      if let refusal = await model.report(target, reason) {
        note = s.forumError(refusal)
      } else {
        note = s.r("forum_reported")
      }
    }
  }

  private func run(_ action: ThreadConfirm) {
    Task {
      switch action {
      case .deletePost:
        if let refusal = await model.deletePost() {
          note = s.forumError(refusal)
        } else {
          dismiss()
        }
      case .deleteAnswer(let answer):
        if let refusal = await model.deleteAnswer(answer) { note = s.forumError(refusal) }
      case .block(let target):
        if let refusal = await model.block(target) {
          note = s.forumError(refusal)
        } else if target.type == "answer" {
          await model.load()
        }
      }
    }
  }

  private func send() {
    Task {
      guard await session.requireAccount(.answer) else { return }
      if let refusal = await bar.send() {
        note = s.forumProblem(refusal)
      } else {
        typing = false
        await model.load()
      }
    }
  }

  private func load(_ items: [PhotosPickerItem]) {
    guard !items.isEmpty else { return }
    picked = []
    Task {
      for item in items {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
          note = s.r("image_load_error")
          continue
        }
        if let refusal = await bar.add(data) { note = s.forumProblem(refusal) }
      }
    }
  }

  @ViewBuilder private func sheetView(_ sheet: ThreadComposer) -> some View {
    switch sheet {
    case .edit(let post):
      NavigationStack {
        ForumComposer(mode: .edit(post)) { _ in
          composer = nil
          note = s.r("forum_edit_saved")
          Task { await model.load() }
        }
      }
      .signInGate()
    case .update(let post):
      NavigationStack {
        ForumComposer(mode: .update(parent: post.id)) { update in
          composer = nil
          route = .post(update.id)
          Task { await model.load() }
        }
      }
      .signInGate()
    }
  }
}

/// The post composer opened from a thread.
enum ThreadComposer: Identifiable {
  case edit(ForumPost)
  case update(ForumPost)
  var id: String {
    switch self {
    case .edit(let post): return "edit" + post.id
    case .update(let post): return "update" + post.id
    }
  }
}

/// Android's message-only confirmation dialogs.
enum ThreadConfirm: Identifiable {
  case deletePost
  case deleteAnswer(ForumAnswer)
  case block(ForumTarget)
  var id: String {
    switch self {
    case .deletePost: return "deletePost"
    case .deleteAnswer(let answer): return "delete" + answer.id
    case .block(let target): return "block" + target.id
    }
  }
  @MainActor func message(_ s: Store) -> String {
    switch self {
    case .deletePost: return s.r("forum_delete_post_confirm")
    case .deleteAnswer: return s.r("forum_delete_answer_confirm")
    case .block: return s.r("forum_block_confirm")
    }
  }
}

enum AnswerAction: Equatable {
  case like, notHelpful, reply, accept, delete, block, report
}

// MARK: the post

/// The post at the top of a thread (`item_forum_post_header.xml`).
struct ForumPostHeader: View {
  @EnvironmentObject var s: Store
  let post: ForumPost
  let spaces: [ForumSpace]
  let guest: Bool
  let like: () -> Void
  let edit: () -> Void
  let open: (ForumRoute) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      author
      Text(s.forumTitle(post))
        .appFont(size: 22, weight: .semibold).foregroundStyle(ink)
        .padding(.top, Space.md)
        .accessibilityAddTraits(.isHeader)
      if let text = post.body, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text(text).appFont(size: 15, weight: .regular).foregroundStyle(ink).lineSpacing(3)
          .textSelection(.enabled)
          .padding(.top, Space.sm)
      }
      tags
      if let media = post.media, !media.isEmpty {
        ForumPhotoStrip(media: media).padding(.top, Space.md)
      }
      links
      actions.padding(.top, Space.sm)
      Hairline().padding(.top, Space.xs)
      Text(s.rq("forum_answers_title", post.answer_count ?? 0, post.answer_count ?? 0))
        .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        .padding(.top, Space.lg).padding(.bottom, Space.xs)
        .accessibilityAddTraits(.isHeader)
    }
    .padding(.horizontal, Space.lg).padding(.top, Space.lg)
  }

  private var author: some View {
    HStack(spacing: 10) {
      ForumAvatar(author: post.author, size: 36)
      VStack(alignment: .leading, spacing: 0) {
        Button {
          if let token = post.author?.author_token { open(.helper(token)) }
        } label: {
          Text(s.forumNickname(post.author))
            .appFont(size: TextSize.body, weight: .medium).foregroundStyle(ink).lineLimit(1)
        }
        .buttonStyle(.plain)
        Text(s.forumMeta(post, spaces)).appFont(.caption).foregroundStyle(ink).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let status = ForumLabels.threadStatus(post) { ForumStatusPill(status: status) }
    }
  }

  /// The species in `primary` italics and the condition (`bindTags`).
  @ViewBuilder private var tags: some View {
    let species = (post.species ?? "").trimmingCharacters(in: .whitespaces)
    let condition = (post.condition ?? "").trimmingCharacters(in: .whitespaces)
    if !species.isEmpty || !condition.isEmpty {
      HStack(spacing: Space.sm) {
        if !species.isEmpty {
          ForumTagPill(
            text: species, icon: "ic_leaf", ink: tone("primary"), iconTint: tone("primary"),
            fill: tone("primary_light"), italic: true)
        }
        if !condition.isEmpty {
          ForumTagPill(text: s.forumCondition(condition), icon: "ic_first_aid")
        }
      }
      .padding(.top, Space.md)
    }
  }

  /// The original question of an update, and the updates of a question (`bindUpdates`).
  @ViewBuilder private var links: some View {
    let updates = post.recovery_updates ?? []
    if post.parent_post_id != nil || !updates.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        if let parent = post.parent_post_id {
          link(s.r("forum_original_post")) { open(.post(parent)) }
        }
        ForEach(updates) { update in
          link(s.r("forum_recovery_link", update.title ?? "", s.ago(update.created_at))) {
            open(.post(update.id))
          }
        }
      }
      .padding(.top, Space.sm)
    }
  }

  private func link(_ text: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(text).appFont(size: TextSize.body, weight: .medium).foregroundStyle(tone("primary"))
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var actions: some View {
    let liked = post.liked_by_me == true
    let likeInk: Color =
      guest ? tone("guest_locked") : (liked ? tone("disease_red") : tone("on_surface"))
    return HStack(spacing: Space.md) {
      Button(action: like) {
        ForumActionLabel(
          icon: liked ? "ic_heart_filled" : "ic_heart", text: String(post.like_count ?? 0),
          iconTint: likeInk, textTint: guest ? ink : likeInk)
      }
      .buttonStyle(.plain)
      .allowsHitTesting(!post.mine)
      .accessibilityLabel(Text(s.r("forum_like")))
      .accessibilityValue(Text(String(post.like_count ?? 0)))
      ForumActionLabel(
        icon: "ic_comment", text: String(post.answer_count ?? 0),
        iconTint: guest ? tone("guest_locked") : tone("on_surface_secondary"),
        textTint: ink)
      Spacer(minLength: 0)
      if post.mine && post.postKind != "tip" {
        ForumTonalButton(text: s.r("forum_post_edit"), icon: "ic_note_pencil", action: edit)
      }
    }
    .padding(.leading, -Space.xs)
  }
}

// MARK: answers

/// One answer (`item_forum_answer.xml`, `PostThreadAdapter.AnswerHolder`): replies step
/// in with a thread line; PlantVision's answer is a tinted card and the accepted one is
/// outlined.
struct ForumAnswerRow: View {
  @EnvironmentObject var s: Store
  let post: ForumPost
  let answer: ForumAnswer
  let guest: Bool
  let signedIn: Bool
  let act: (AnswerAction) -> Void
  let open: (ForumRoute) -> Void

  private var depth: Int { max(0, answer.depth ?? 0) }
  private var removed: Bool { !answer.visible }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      if depth > 0 {
        Rectangle().fill(tone("divider")).frame(width: 2)
          .padding(.trailing, 10)
          .accessibilityHidden(true)
      }
      card
    }
    // `forum_reply_indent` per level, as Android pads the row.
    .padding(.leading, Space.lg + CGFloat(depth) * 12)
    .padding(.trailing, Space.lg).padding(.top, Space.md)
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var card: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    let inner = VStack(alignment: .leading, spacing: 0) {
      marks
      authorRow
      if removed {
        Text(s.r("forum_answer_removed")).appFont(.body).italic().foregroundStyle(ink)
          .padding(.top, Space.xs)
      } else {
        aiBlock
        if let text = answer.body, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Text(text).appFont(.body).foregroundStyle(ink).lineSpacing(2)
            .textSelection(.enabled)
            .padding(.top, Space.xs)
        }
        steps
        if !answer.ai, let diagnosis = answer.diagnosis, !diagnosis.isEmpty {
          ForumTagPill(
            text: s.r("forum_diagnosis_tag", s.forumCondition(diagnosis)), icon: "ic_first_aid",
            ink: tone("primary"), iconTint: tone("primary"), fill: tone("primary_light")
          )
          .padding(.top, Space.sm)
        }
        if let media = answer.media, !media.isEmpty {
          ForumPhotoStrip(media: media, height: 88, square: true).padding(.top, Space.sm)
        }
        actions
      }
    }
    if removed {
      inner
    } else if answer.ai {
      inner.padding(.horizontal, Space.md).padding(.top, Space.md).padding(.bottom, Space.xs)
        .background(tone("forum_ai_bg"), in: shape)
        .overlay(shape.strokeBorder(tone("forum_ai_stroke"), lineWidth: Stroke.hairline))
    } else if answer.accepted == true {
      inner.padding(.horizontal, Space.md).padding(.top, Space.md).padding(.bottom, Space.xs)
        .background(tone("surface"), in: shape)
        .overlay(shape.strokeBorder(tone("forum_solution_stroke"), lineWidth: Stroke.selected))
    } else {
      inner
    }
  }

  /// "Solution, Expert-checked" above the answer.
  @ViewBuilder private var marks: some View {
    let accepted = answer.accepted == true
    let verified = answer.verified == true
    if !removed && (accepted || verified) {
      let text = [
        accepted ? s.r("forum_mark_solution") : nil,
        verified ? s.r("forum_badge_expert_verified") : nil,
      ].compactMap { $0 }.joined(separator: ", ")
      HStack(spacing: Space.xs) {
        Icon(accepted ? "ic_check" : "ic_shield_check", size: 16)
        Text(text).appFont(size: TextSize.caption, weight: .medium)
      }
      .foregroundStyle(tone("healthy_green"))
      .padding(.bottom, Space.xs)
    }
  }

  private var authorRow: some View {
    let name: String =
      answer.ai
      ? s.r("forum_ai_answer_title")
      : (answer.author == nil ? s.r("forum_removed_author") : s.forumNickname(answer.author))
    return HStack(spacing: Space.sm) {
      ForumAvatar(author: answer.author, size: 26, ai: answer.ai)
      Button {
        if let token = answer.author?.author_token { open(.helper(token)) }
      } label: {
        Text(name).appFont(size: TextSize.bodySmall, weight: .medium)
          .foregroundStyle(answer.ai ? tone("forum_ai_fg") : ink).lineLimit(1)
      }
      .buttonStyle(.plain)
      .layoutPriority(1)
      if answer.author?.is_post_author == true {
        Text(s.r("forum_badge_asker")).appFont(size: TextSize.caption, weight: .medium)
          .foregroundStyle(ink)
          .padding(.horizontal, Space.sm).padding(.vertical, 2)
          .background(tone("surface_container"), in: Capsule())
      }
      Text(s.ago(answer.created_at)).appFont(.caption).foregroundStyle(ink).lineLimit(1)
      Spacer(minLength: 0)
      menu
    }
    .frame(minHeight: 32)
  }

  /// PlantVision's verdict with a confidence bar (`bindAi`).
  @ViewBuilder private var aiBlock: some View {
    if answer.ai {
      let percent = ForumLabels.percent(post.ai?.confidence)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(s.forumCondition(answer.diagnosis ?? post.ai?.disease))
          .appFont(size: TextSize.titleSmall, weight: .medium).foregroundStyle(ink)
        HStack(spacing: Space.sm) {
          GeometryReader { geo in
            ZStack(alignment: .leading) {
              Capsule().fill(tone("forum_ai_track"))
              Capsule().fill(tone("forum_ai_fg"))
                .frame(width: geo.size.width * CGFloat(min(max(percent, 0), 100)) / 100)
            }
          }
          .frame(height: 6)
          Text(s.r("forum_ai_confidence", percent))
            .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(tone("forum_ai_fg"))
        }
        .accessibilityElement(children: .combine)
        Text(s.r("forum_ai_note")).appFont(.caption).foregroundStyle(ink)
      }
      .padding(.top, Space.xs)
    }
  }

  /// Numbered steps in `primary_light` circles.
  @ViewBuilder private var steps: some View {
    if let steps = answer.steps, !steps.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
          HStack(alignment: .top, spacing: 10) {
            Text(String(index + 1)).appFont(size: TextSize.caption, weight: .bold)
              .foregroundStyle(tone("primary"))
              .frame(width: 22, height: 22)
              .background(tone("primary_light"), in: Circle())
            Text(step).appFont(.body).foregroundStyle(ink)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, 1)
          }
        }
      }
      .padding(.top, Space.sm)
    }
  }

  private var actions: some View {
    let state = answer.reactionState
    let liked = state.mine == "like"
    let notHelpful = state.mine == "not_helpful"
    return AdaptiveRow(spacing: Space.xs) {
      Button {
        act(.like)
      } label: {
        reaction(liked ? "ic_heart_filled" : "ic_heart", state.likes, liked, tone("disease_red"))
      }
      .buttonStyle(.plain)
      .allowsHitTesting(!answer.mine)
      .accessibilityLabel(Text(s.r("forum_like")))
      .accessibilityValue(Text(String(state.likes)))
      Button {
        act(.notHelpful)
      } label: {
        reaction("ic_thumb_down", state.notHelpful, notHelpful, tone("on_surface"))
      }
      .buttonStyle(.plain)
      .allowsHitTesting(!answer.mine)
      .accessibilityLabel(Text(s.r("forum_not_helpful")))
      .accessibilityValue(Text(String(state.notHelpful)))
      if post.locked != true {
        Button {
          act(.reply)
        } label: {
          ForumActionLabel(
            icon: "ic_reply", text: s.r("forum_reply"),
            iconTint: guest ? tone("guest_locked") : tone("on_surface_secondary"),
            textTint: ink)
        }
        .buttonStyle(.plain)
      }
      Spacer(minLength: 0)
      if post.mine && !answer.mine && depth == 0 {
        Button {
          act(.accept)
        } label: {
          HStack(spacing: Space.xs) {
            Icon("ic_check", size: 18)
            Text(answer.accepted == true ? s.r("forum_unaccept") : s.r("forum_accept"))
              .appFont(size: TextSize.bodySmall, weight: .medium)
          }
          .foregroundStyle(tone("primary"))
          .padding(.horizontal, Space.sm)
          .frame(minHeight: 44)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.leading, -Space.xs).padding(.top, Space.xs)
  }

  /// A reaction's icon and count, the count only above zero (`styleReaction`).
  private func reaction(_ icon: String, _ count: Int, _ active: Bool, _ activeInk: Color)
    -> some View
  {
    let color: Color = guest ? tone("guest_locked") : (active ? activeInk : tone("on_surface"))
    return ForumActionLabel(
      icon: icon, text: count > 0 ? String(count) : "", iconTint: color, textTint: guest ? ink : color)
  }

  /// One's own answer: delete. Another member's (not PlantVision's): report and block.
  /// A guest never sees it (`PostDetailActivity.showAnswerMenu`).
  @ViewBuilder private var menu: some View {
    if signedIn && !removed && (answer.mine || !answer.ai) {
      Menu {
        if answer.mine {
          Button(s.r("forum_delete_answer"), role: .destructive) { act(.delete) }
        } else {
          Button(s.r("forum_report")) { act(.report) }
          Button(s.r("forum_block_author"), role: .destructive) { act(.block) }
        }
      } label: {
        Icon("ic_more_horiz", size: 20).foregroundStyle(tone("on_surface_secondary"))
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(Text(s.r("forum_more")))
    }
  }
}

// MARK: the answer bar

/// The composer under a thread: who the answer replies to, the photos, the diagnosis, then
/// the row of tools (photo and diagnosis), the field and the send button. A guest sees the
/// tools, the field and the send button locked in `guest_locked`; a tap on any of them asks
/// them to sign in (`PostDetailActivity.applyGuestState`).
struct ForumAnswerBar: View {
  @EnvironmentObject var s: Store
  @Environment(\.dynamicTypeSize) private var typeSize
  @ObservedObject var model: ForumAnswerBarModel
  let guest: Bool
  @Binding var picked: [PhotosPickerItem]
  var typing: FocusState<Bool>.Binding
  let diagnose: () -> Void
  let send: () -> Void
  let signIn: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let name = model.replyName, model.draft.parentID != nil {
        HStack(spacing: Space.sm) {
          Icon("ic_reply", size: 16).foregroundStyle(tone("primary"))
          Text(s.r("forum_replying_to", name)).appFont(size: TextSize.bodySmall, weight: .medium)
            .foregroundStyle(ink).lineLimit(1)
          Spacer(minLength: 0)
          Button {
            model.reply(to: nil, name: nil)
          } label: {
            Icon("ic_close", size: 18).foregroundStyle(tone("on_surface_secondary"))
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(s.r("forum_cancel_reply")))
        }
      }
      if !model.draft.mediaIDs.isEmpty || model.uploading > 0 {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Space.sm) {
            ForEach(model.draft.mediaIDs, id: \.self) { id in
              Button {
                model.remove(id)
              } label: {
                ComposerThumb(id: id, size: 72)
              }
              .buttonStyle(.plain)
              .accessibilityLabel(Text(s.r("forum_remove_photo")))
            }
            if model.uploading > 0 { ProgressView().frame(width: 72, height: 72) }
          }
        }
      }
      if let diagnosis = model.draft.diagnosis {
        Button {
          model.draft.diagnosis = nil
        } label: {
          ForumTagPill(
            text: s.r("forum_diagnosis_selected", s.forumCondition(diagnosis)),
            icon: "ic_first_aid", ink: tone("primary"), iconTint: tone("primary"),
            fill: tone("primary_light"))
        }
        .buttonStyle(.plain)
      }
      if typeSize.isAccessibilitySize { field }
      row
    }
    .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
    .glass(corner: 28)
    .padding(.horizontal, Space.sm).padding(.bottom, Space.xs)
  }

  private var row: some View {
    HStack(spacing: Space.xs) {
      if guest {
        Button(action: signIn) { tool("ic_image") }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(s.r("forum_add_photo")))
          .accessibilityIdentifier("forumAnswerPhoto")
        Button(action: signIn) { tool("ic_first_aid") }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(s.r("forum_add_diagnosis")))
          .accessibilityIdentifier("forumAnswerDiagnosis")
      } else {
        PhotosPicker(
          selection: $picked,
          maxSelectionCount: max(1, ForumLimits.answerPhotos - model.draft.mediaIDs.count),
          matching: .images
        ) {
          tool("ic_image")
        }
        .disabled(model.draft.mediaIDs.count >= ForumLimits.answerPhotos)
        .accessibilityLabel(Text(s.r("forum_add_photo")))
        .accessibilityIdentifier("forumAnswerPhoto")
        Button(action: diagnose) { tool("ic_first_aid") }
          .buttonStyle(.plain)
          .accessibilityLabel(Text(s.r("forum_add_diagnosis")))
          .accessibilityIdentifier("forumAnswerDiagnosis")
      }
      if !typeSize.isAccessibilitySize { field } else { Spacer() }
      Button(action: guest ? signIn : send) {
        Group {
          if model.sending {
            ProgressView().tint(tone("on_primary"))
          } else {
            Icon("ic_send", size: 20).foregroundStyle(tone("on_primary"))
          }
        }
        .frame(width: 44, height: 44)
        .background(guest ? tone("guest_locked") : tone("primary"), in: Circle())
      }
      .buttonStyle(.plain)
      .disabled(model.busy)
      .accessibilityLabel(Text(s.r("forum_send")))
      .accessibilityIdentifier("forumSendAnswer")
    }
  }

  @ViewBuilder private var field: some View {
    if guest {
      Button(action: signIn) {
        HStack(spacing: Space.sm) {
          Icon("ic_lock", size: 16)
          Text(s.r("forum_answer_hint_guest")).appFont(.body).foregroundStyle(ink)
          Spacer(minLength: 0)
        }
        .foregroundStyle(tone("guest_locked"))
        .padding(.horizontal, Space.lg)
        .frame(minHeight: 44)
        .background(tone("surface_container"), in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("forumAnswerField")
    } else {
      TextField(
        "", text: $model.draft.body,
        prompt: Text(s.r("forum_answer_hint")).foregroundStyle(ink), axis: .vertical
      )
      .lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 5))
      .accessibilityLabel(Text(s.r("forum_answer_hint")))
      .focused(typing)
      .appFont(.body).foregroundStyle(ink)
      .padding(.horizontal, Space.lg).padding(.vertical, 11)
      .frame(minHeight: 44)
      .background(
        tone("surface_container"),
        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
      .accessibilityIdentifier("forumAnswerField")
    }
  }

  /// A tool of the bar: the muted icon ink for a member, `guest_locked` for a guest.
  private func tool(_ icon: String) -> some View {
    Icon(icon, size: 22).foregroundStyle(guest ? tone("guest_locked") : tone("on_surface_secondary"))
      .frame(width: 44, height: 44)
      .contentShape(Rectangle())
  }
}
