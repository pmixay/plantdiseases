import PhotosUI
import SwiftUI

/// A scan attached to a new post: the exact analysed photo and its server token.
struct ScanAttachment {
  let share: ScanShare
  let jpeg: Data
}

enum ComposerMode {
  case new
  case edit(ForumPost)
  case update(parent: String)
  case scan(ScanAttachment)
}

/// Writes, uploads and publishes a post. The draft is kept in `ForumDrafts` on every
/// change, so the screen can close and open again without losing anything.
@MainActor
final class ForumComposerModel: ObservableObject {
  let mode: ComposerMode
  private let key: String?
  @Published var draft: ForumDraft {
    didSet { if let key { ForumDrafts.shared.posts[key] = draft } }
  }
  @Published var problems = [ForumField: Phrase]()
  @Published var refusal: ForumRefusal?
  @Published private(set) var uploading = 0
  @Published private(set) var publishing = false
  @Published private(set) var spaces = [ForumSpace]()
  @Published private(set) var spacesFailure: ForumRefusal?
  @Published private(set) var similar = [ForumPost]()
  /// The scan's photo, which stays first and cannot be removed.
  @Published private(set) var scanMedia: String?

  init(mode: ComposerMode) {
    self.mode = mode
    switch mode {
    case .new:
      key = "post"
      draft = ForumDrafts.shared.posts["post"] ?? ForumDraft()
    case .edit(let post):
      key = nil
      draft = ForumDraft(editing: post)
    case .update(let parent):
      key = "update." + parent
      var start = ForumDraft()
      start.kind = "recovery"
      start.parentPostID = parent
      draft = ForumDrafts.shared.posts["update." + parent] ?? start
    case .scan(let scan):
      key = "scan." + scan.share.token
      var start = ForumDraft()
      start.kind = "scan"
      start.condition = scan.share.disease
      draft = ForumDrafts.shared.posts["scan." + scan.share.token] ?? start
      if draft.scanToken != nil { scanMedia = draft.mediaIDs.first }
    }
  }

  var editing: Bool {
    if case .edit = mode { return true }
    return false
  }

  var busy: Bool { publishing || uploading > 0 }

  func start(demo: Bool) async {
    guard !demo else { return }
    await loadSpaces()
    if case .scan(let scan) = mode, draft.scanToken == nil { await attach(scan) }
  }

  func loadSpaces() async {
    spacesFailure = nil
    do {
      let reply: ForumSpaces = try await API.fetch(CommunityAPI.spaces())
      spaces = reply.items
    } catch {
      if !Task.isCancelled { spacesFailure = ForumRefusal(error) }
    }
  }

  /// Uploads the analysed photo with its token, so the post can show the verdict.
  private func attach(_ scan: ScanAttachment) async {
    uploading += 1
    defer { uploading -= 1 }
    do {
      let upload: ForumMediaUpload = try await API.fetch(
        CommunityAPI.uploadMedia(scan.jpeg, scanToken: scan.share.token))
      ForumDrafts.shared.previews[upload.media_id] = scan.jpeg
      draft.mediaIDs.insert(upload.media_id, at: 0)
      draft.scanToken = scan.share.token
      scanMedia = upload.media_id
    } catch {
      let refusal = ForumRefusal(error)
      self.refusal = refusal
      problems[.photos] = refusal.phrase
    }
  }

  func add(_ data: Data) async {
    guard draft.mediaIDs.count < ForumLimits.postPhotos else { return }
    guard let jpeg = ForumPhotoPrep.prepare(data) else {
      refusal = ForumRefusal(field: .photos, phrase: ForumRefusal.image, key: .image)
      return
    }
    uploading += 1
    defer { uploading -= 1 }
    do {
      let upload: ForumMediaUpload = try await API.fetch(CommunityAPI.uploadMedia(jpeg))
      ForumDrafts.shared.previews[upload.media_id] = jpeg
      draft.mediaIDs.append(upload.media_id)
      problems[.photos] = nil
    } catch {
      refusal = ForumRefusal(error)
    }
  }

  func remove(_ id: String) {
    guard id != scanMedia else { return }
    draft.mediaIDs.removeAll { $0 == id }
  }

  /// Solved questions that look like the title being typed (Android does the same).
  func suggest() async {
    let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case .new = mode, title.count >= 6 else {
      similar = []
      return
    }
    try? await Task.sleep(nanoseconds: 600_000_000)
    guard !Task.isCancelled else { return }
    let search = ForumSearch(text: title, solvedOnly: true)
    if let page: ForumFeed = try? await API.fetch(CommunityAPI.search(search, limit: 3)) {
      similar = Array(page.items.filter { $0.visible }.prefix(3))
    }
  }

  func publish(locale: String) async -> ForumPost? {
    problems = draft.problems(editing: editing)
    refusal = nil
    guard problems.isEmpty, !busy else { return nil }
    publishing = true
    defer { publishing = false }
    do {
      let post: ForumPost
      if case .edit(let original) = mode {
        post = try await API.fetch(try CommunityAPI.editPost(original.id, draft))
      } else {
        post = try await API.fetch(try CommunityAPI.createPost(draft, locale: locale))
      }
      if let key { ForumDrafts.shared.posts[key] = nil }
      for id in draft.mediaIDs { ForumDrafts.shared.previews[id] = nil }
      return post
    } catch {
      let refusal = ForumRefusal(error)
      self.refusal = refusal
      if refusal.field != .form { problems[refusal.field] = refusal.phrase }
      return nil
    }
  }
}

extension Store {
  /// A check's text: Android's string where it has one, else the iPhone's own wording
  /// (a length limit Android's fields enforce as they are typed).
  func forumPhrase(_ phrase: Phrase) -> String {
    switch phrase {
    case ForumRefusal.titleRequired: return r("forum_error_title_required")
    case ForumRefusal.bodyRequired: return r("forum_error_body_required")
    case ForumRefusal.image: return r("forum_error_image")
    case ForumRefusal.scan: return r("forum_error_scan")
    case ForumRefusal.generic: return r("forum_error_generic")
    case ForumRefusal.offline: return r("forum_error_offline")
    case ForumRefusal.quota: return r("forum_error_quota")
    case ForumRefusal.muted: return r("forum_error_muted")
    case ForumRefusal.banned: return r("forum_error_banned")
    case ForumRefusal.signIn: return r("community_sign_in_required")
    default: return t(phrase)
    }
  }

  /// A refusal's text: Android's string for a known error code, else `forumPhrase`.
  func forumProblem(_ refusal: ForumRefusal) -> String {
    refusal.key != .generic ? forumError(refusal) : forumPhrase(refusal.phrase)
  }
}

/// Writing a post (`activity_forum_compose.xml`, `ComposePostActivity`): the kind, title
/// and text, solved questions that look alike, photos, the space, the condition and the
/// plant, and Post at the bottom. Editing changes the text and tags only; an update is
/// a recovery post under the original question.
struct ForumComposer: View {
  @EnvironmentObject var s: Store
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model: ForumComposerModel
  @State private var picked = [PhotosPickerItem]()
  @State private var route: ForumRoute?
  @State private var note: String?
  @State private var pickingSpace = false
  @State private var pickingCondition = false
  let posted: (ForumPost) -> Void

  init(mode: ComposerMode, posted: @escaping (ForumPost) -> Void) {
    _model = StateObject(wrappedValue: ForumComposerModel(mode: mode))
    self.posted = posted
  }

  private var title: String {
    switch model.mode {
    case .new, .scan: return s.r("forum_compose_title")
    case .edit: return s.r("forum_compose_edit_title")
    case .update: return s.r("forum_compose_update_title")
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        kinds
        OutlinedField(
          label: s.r("forum_field_title"), text: $model.draft.title,
          error: model.problems[.title].map { s.forumPhrase($0) }, limit: ForumLimits.title,
          identifier: "forumComposeTitle")
        OutlinedField(
          label: s.r("forum_field_body"), text: $model.draft.body,
          error: model.problems[.body].map { s.forumPhrase($0) }, multiline: true,
          identifier: "forumComposeBody")
        similarCard
        if !model.editing { photos }
        scanPill
        pickerRow(
          icon: "ic_leaf",
          text: s.r("forum_field_space", s.forumSpace(model.draft.space, model.spaces))
        ) { pickingSpace = true }
        .disabled(model.spaces.isEmpty)
        if let failure = model.spacesFailure {
          ErrorNotice(text: s.forumError(failure)) { Task { await model.loadSpaces() } }
        }
        pickerRow(icon: "ic_first_aid", text: s.r("forum_field_condition", conditionLabel)) {
          pickingCondition = true
        }
        OutlinedField(
          label: s.r("forum_field_species"), text: $model.draft.species,
          error: model.problems[.species].map { s.forumPhrase($0) }, limit: ForumLimits.species,
          identifier: "forumComposeSpecies")
        // Android's hint says the photos may train PlantVision; the iPhone app sends
        // `training_consent: false`, so it says what does happen to them instead.
        Text(
          s.t(
            "Anyone can read Community. Location and camera details are removed from your photos.",
            "Сообщество может читать любой. Местоположение и данные камеры удаляются из фото."))
          .appFont(.caption).foregroundStyle(ink)
      }
      .padding(.horizontal, Space.gutter).padding(.vertical, Space.lg)
    }
    .scrollDismissesKeyboard(.interactively)
    .pageTitle(title)
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        Button {
          dismiss()
        } label: {
          Icon("ic_close", size: 22).foregroundStyle(ink)
        }
        .accessibilityLabel(Text(s.r("close")))
        .accessibilityIdentifier("forumComposeClose")
      }
    }
    .bottomBar {
      ActionBar {
        Button {
          publish()
        } label: {
          Group {
            if model.publishing {
              ProgressView().tint(tone("on_primary"))
            } else {
              Text(model.editing ? s.r("save") : s.r("forum_publish"))
            }
          }
          .frame(maxWidth: .infinity)
        }
        .appButton(.filled, fullWidth: true)
        .disabled(model.busy)
        .accessibilityIdentifier("forumComposePost")
      }
    }
    .snackbar($note)
    .task { await model.start(demo: s.demo) }
    .task(id: model.draft.title) { if !s.demo { await model.suggest() } }
    .onChange(of: picked) { _, items in load(items) }
    .onChange(of: model.refusal) { _, refusal in
      if let refusal {
        note = s.forumProblem(refusal)
        model.refusal = nil
      }
    }
    .navigationDestination(item: $route) { ForumRouteView(route: $0) }
    .interactiveDismissDisabled(model.publishing)
    .confirmationDialog(s.r("forum_spaces"), isPresented: $pickingSpace, titleVisibility: .visible) {
      ForEach(model.spaces) { space in
        Button(s.forumSpace(space.slug, model.spaces)) { model.draft.space = space.slug }
      }
      Button(s.r("forum_cancel"), role: .cancel) {}
    }
    .confirmationDialog(
      s.r("forum_field_condition_title"), isPresented: $pickingCondition,
      titleVisibility: .visible
    ) {
      Button(s.r("forum_condition_unknown")) { model.draft.condition = nil }
      ForEach(ForumLabels.diagnosisKeys, id: \.self) { key in
        Button(s.forumCondition(key)) { model.draft.condition = key }
      }
      Button(s.r("forum_cancel"), role: .cancel) {}
    }
  }

  private var conditionLabel: String {
    model.draft.condition.map { s.forumCondition($0) } ?? s.r("forum_condition_unknown")
  }

  // MARK: parts

  /// Question and Tip for a new post, Scan when a scan is attached, Recovery alone for
  /// an update; none when editing.
  @ViewBuilder private var kinds: some View {
    if !model.editing {
      ChipFlow {
        switch model.mode {
        case .update:
          FilterChip(s.r("forum_kind_recovery"), selected: true, check: false) {}
        default:
          FilterChip(
            s.r("forum_kind_question"), selected: model.draft.kind == "question", check: false
          ) {
            model.draft.kind = "question"
          }
          if model.scanMedia != nil {
            FilterChip(
              s.r("forum_kind_scan"), selected: model.draft.kind == "scan", check: false
            ) {
              model.draft.kind = "scan"
            }
          }
          FilterChip(
            s.r("forum_kind_tip"), selected: model.draft.kind == "tip", check: false
          ) {
            model.draft.kind = "tip"
          }
        }
      }
    }
  }

  @ViewBuilder private var similarCard: some View {
    if !model.similar.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          Icon("ic_search", size: 18).foregroundStyle(tone("warning_amber"))
          Text(s.r("forum_similar_title"))
            .appFont(size: TextSize.bodySmall, weight: .semibold).foregroundStyle(ink)
        }
        ForEach(model.similar) { post in
          Button {
            route = .post(post.id)
          } label: {
            Text(s.forumTitle(post)).appFont(size: TextSize.body, weight: .medium)
              .foregroundStyle(tone("primary")).lineLimit(2)
              .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(Space.md)
      .background(
        tone("warning_amber_bg"),
        in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
  }

  private var photos: some View {
    // Read here: the picker builds its label outside the main actor.
    let add = s.r("forum_add_photo")
    return VStack(alignment: .leading, spacing: Space.sm) {
      Text(s.r("forum_field_photos")).appFont(size: TextSize.bodySmall, weight: .medium)
        .foregroundStyle(ink)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(model.draft.mediaIDs, id: \.self) { id in
            Button {
              model.remove(id)
            } label: {
              ComposerThumb(id: id, size: 72)
            }
            .buttonStyle(.plain)
            .disabled(id == model.scanMedia)
            .accessibilityLabel(Text(s.r("forum_remove_photo")))
          }
          if model.uploading > 0 { ProgressView().frame(width: 72, height: 72) }
          if model.draft.mediaIDs.count < ForumLimits.postPhotos {
            PhotosPicker(
              selection: $picked,
              maxSelectionCount: ForumLimits.postPhotos - model.draft.mediaIDs.count,
              matching: .images
            ) {
              addTile
            }
            .accessibilityLabel(Text(add))
            .accessibilityIdentifier("forumComposeAddPhoto")
          }
        }
      }
    }
  }

  /// `bg_forum_add_photo`: a dashed tile in PlantVision's green.
  private var addTile: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
    return Icon("ic_add", size: 28).foregroundStyle(tone("forum_ai_fg"))
      .frame(width: 72, height: 72)
      .background(tone("forum_ai_bg"), in: shape)
      .overlay(
        shape.strokeBorder(
          tone("forum_ai_stroke"), style: StrokeStyle(lineWidth: Stroke.selected, dash: [6, 4])))
  }

  /// "Scan attached: Leaf spot, 82%".
  @ViewBuilder private var scanPill: some View {
    if case .scan(let scan) = model.mode, model.scanMedia != nil {
      HStack(spacing: Space.sm) {
        Icon("ic_sparkle", size: 18).foregroundStyle(tone("forum_ai_fg"))
        Text(
          s.r(
            "forum_scan_attached", s.forumCondition(scan.share.disease),
            ForumLabels.percent(scan.share.confidence))
        )
        .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink)
      }
      .padding(.horizontal, Space.md).padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        tone("forum_ai_bg"), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
          .strokeBorder(tone("forum_ai_stroke"), lineWidth: Stroke.hairline))
    }
  }

  /// `Forum.PickerRow`: an icon, the current choice and a chevron.
  private func pickerRow(icon: String, text: String, action: @escaping () -> Void) -> some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    return Button(action: action) {
      HStack(spacing: Space.md) {
        Icon(icon, size: 20).foregroundStyle(tone("primary"))
        Text(text).appFont(size: TextSize.body, weight: .medium).foregroundStyle(ink)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Icon("ic_chevron_right", size: 20).foregroundStyle(tone("on_surface_secondary"))
      }
      .padding(.horizontal, Space.lg)
      .frame(minHeight: 52)
      .background(tone("surface_container_low"), in: shape)
      .overlay(shape.strokeBorder(tone("forum_card_stroke"), lineWidth: Stroke.hairline))
      .contentShape(shape)
    }
    .buttonStyle(.plain)
  }

  // MARK: actions

  private func publish() {
    Task {
      if let post = await model.publish(locale: s.locale) {
        posted(post)
      } else if model.refusal == nil, let problem = model.problems.first(where: { $0.key == .form })
      {
        note = s.forumPhrase(problem.value)
      } else if model.refusal == nil, let photos = model.problems[.photos] {
        note = s.forumPhrase(photos)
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
        await model.add(data)
      }
    }
  }
}

/// A draft's photo from the local preview, as a rounded square.
struct ComposerThumb: View {
  let id: String
  let size: CGFloat

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
    Group {
      if let data = ForumDrafts.shared.previews[id], let image = UIImage(data: data) {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        ZStack {
          tone("surface_container")
          Icon("ic_image", size: 24).foregroundStyle(tone("on_surface_secondary"))
        }
      }
    }
    .frame(width: size, height: size)
    .clipShape(shape)
  }
}
