import SwiftUI

/// A post in the Community feed and in search results (`item_forum_post.xml`,
/// `ForumPostAdapter`): who asked and when, a status pill, the title and excerpt, the
/// first photo (with PlantVision's verdict on it for scans), the accepted solution, and
/// the like and answer counts. A tap anywhere else opens the post. For a guest the like
/// and answer actions are drawn locked; their taps still reach `like` and `answer`, which
/// offer sign-in.
struct ForumPostCard: View {
  @EnvironmentObject var s: Store
  let post: ForumPost
  let spaces: [ForumSpace]
  let guest: Bool
  /// Search words to highlight (`search_highlight`).
  var terms: [String] = []
  let open: () -> Void
  let like: () -> Void
  let answer: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Text(ForumHighlight.text(s.forumTitle(post), terms: terms))
        .appFont(size: 17, weight: .semibold).foregroundStyle(ink)
        .lineSpacing(1).lineLimit(3)
        .padding(.top, 10)
      if let excerpt = post.body?.trimmingCharacters(in: .whitespacesAndNewlines),
        !excerpt.isEmpty
      {
        Text(ForumHighlight.text(excerpt, terms: terms))
          .appFont(.body).foregroundStyle(ink).lineSpacing(2).lineLimit(2)
          .padding(.top, Space.xs)
      }
      photo
      solution
      actions.padding(.top, Space.xs)
    }
    .padding(.horizontal, Space.lg).padding(.top, 14).padding(.bottom, 6)
    .forumCard()
    .contentShape(RoundedRectangle(cornerRadius: Radius.forumCard, style: .continuous))
    .onTapGesture(perform: open)
    .accessibilityElement(children: .contain)
    .accessibilityAction(named: Text(s.forumTitle(post)), open)
    .accessibilityIdentifier("forumPost." + post.id)
  }

  private var header: some View {
    HStack(alignment: .center, spacing: 0) {
      ForumAvatar(author: post.author, size: 32)
      VStack(alignment: .leading, spacing: 0) {
        Text(s.forumNickname(post.author))
          .appFont(size: TextSize.bodySmall, weight: .medium).foregroundStyle(ink).lineLimit(1)
        Text(s.forumMeta(post, spaces))
          .appFont(.caption).foregroundStyle(ink).lineLimit(1)
      }
      .padding(.leading, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      if let status = ForumLabels.feedStatus(post) {
        ForumStatusPill(status: status).padding(.leading, Space.sm)
      }
    }
  }

  /// The first photo; a scan carries PlantVision's verdict on it, or under the title when
  /// it has no photo.
  @ViewBuilder private var photo: some View {
    let verdict = s.forumVerdict(post.ai)
    if let first = post.media?.first {
      ForumPhoto(url: CommunityAPI.mediaURL(first.media_id))
        .frame(maxWidth: .infinity).frame(height: 184)
        .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .overlay(alignment: .bottomLeading) {
          if let verdict {
            PhotoChip(verdict, icon: "ic_sparkle", prominent: true).padding(10)
          }
        }
        .overlay(alignment: .topTrailing) {
          let count = max(post.media_count ?? 0, post.media?.count ?? 0)
          if count > 1 {
            PhotoChip(String(count), icon: "ic_image").padding(10).accessibilityHidden(true)
          }
        }
        .accessibilityLabel(Text(s.r("forum_photo_description")))
        .padding(.top, Space.md)
    } else if let verdict {
      ForumVerdictPill(text: verdict).padding(.top, 10)
    }
  }

  /// The accepted answer's start in `bg_forum_solution_box`.
  @ViewBuilder private var solution: some View {
    if post.solved == true, let excerpt = post.accepted_excerpt?.trimmingCharacters(in: .whitespaces),
      !excerpt.isEmpty
    {
      let label = Text(s.r("forum_mark_solution")).bold().foregroundStyle(tone("healthy_green"))
      HStack(alignment: .top, spacing: Space.sm) {
        Icon("ic_check", size: 20).foregroundStyle(tone("healthy_green"))
        Text("\(label)  \(excerpt)")
          .appFont(.bodySmall).foregroundStyle(ink).lineSpacing(1).lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, Space.md).padding(.vertical, 10)
      .background(
        tone("forum_solution_box"),
        in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
      )
      .padding(.top, 10)
    }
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
      Button(action: answer) {
        ForumActionLabel(
          icon: "ic_comment", text: String(post.answer_count ?? 0),
          iconTint: guest ? tone("guest_locked") : tone("on_surface_secondary"),
          textTint: ink)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(s.rq("forum_answers_title", post.answer_count ?? 0)))
      Spacer(minLength: 0)
      // Invite an answer where one is still missing: answering is what the levels and
      // achievements reward.
      if ForumLabels.needsHelp(post) {
        ForumTonalButton(text: s.r("forum_help_cta"), icon: "ic_reply", action: answer)
      }
    }
    .padding(.leading, -Space.xs)
  }
}

/// PlantVision's verdict as a solid `primary` pill (`bg_forum_ai_pill`), on a card that
/// has no photo to carry it.
struct ForumVerdictPill: View {
  let text: String

  var body: some View {
    HStack(spacing: 5) {
      Icon("ic_sparkle", size: 14)
      Text(text).appFont(size: TextSize.caption, weight: .medium).lineLimit(1)
    }
    .foregroundStyle(tone("on_primary"))
    .padding(.leading, Space.sm).padding(.trailing, 10).padding(.vertical, Space.xs)
    .background(tone("primary"), in: Capsule())
  }
}

/// Search words marked in `search_highlight`, case-insensitive, as Android's
/// `ForumUi.highlight` does. Terms shorter than two letters are left alone.
enum ForumHighlight {
  static func text(_ text: String, terms: [String]) -> AttributedString {
    var out = AttributedString(text)
    guard !terms.isEmpty, !text.isEmpty else { return out }
    for term in terms where term.count >= 2 {
      var from = text.startIndex
      while from < text.endIndex,
        let found = text.range(of: term, options: [.caseInsensitive], range: from..<text.endIndex)
      {
        if let range = Range<AttributedString.Index>(found, in: out) {
          out[range].backgroundColor = tone("search_highlight")
        }
        from = found.upperBound
      }
    }
    return out
  }
}
