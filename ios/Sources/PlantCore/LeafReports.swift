import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Separate from metered uploads. A refusal here never refreshes a token or opens a dialog.
@MainActor
enum LeafReports {
  private struct Receipt: Decodable { let stored: Bool }

  static func deliver(_ archive: LeafArchive, link: LeafLink, member: String, owner: String,
                      demo: Bool, saved: UUID? = nil, confirmed: Bool = false) async {
    guard !demo, link.account.member?.community_actor_id == member else { return }
    let ids: [UUID]
    if let saved {
      guard confirmed, (try? await archive.enqueue(saved, owner: owner)) == true else { return }
      ids = [saved]
    } else {
      ids = (try? await archive.reports(for: owner)) ?? []
    }
    guard !ids.isEmpty, let token = await link.token(false), !token.isEmpty,
      link.account.member?.community_actor_id == member else { return }
    if saved == nil {
      // A retry can outlive the session and the role that queued it.
      var check = API.request("community/admin/me")
      check.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      guard let reply = try? await link.send(check, line: { _ in false }), reply.status < 500,
        link.account.member?.community_actor_id == member else { return }
      let role = try? JSONDecoder().decode(ModerationStaff.self, from: reply.body)
      guard reply.status == 200, role?.available == true, role?.isAdmin == true else {
        for id in ids { await archive.finishReport(id, retry: false) }
        return
      }
    }
    for id in ids {
      guard link.account.member?.community_actor_id == member else { return }
      guard (try? await archive.claim(id, owner: owner)) == true else { continue }
      let retry = await post(id, archive: archive, link: link, member: member, token: token)
      await archive.finishReport(id, retry: retry)
    }
  }

  private static func post(_ id: UUID, archive: LeafArchive, link: LeafLink, member: String, token: String) async -> Bool {
    guard let body = try? await archive.report(id), body.count <= 256 * 1024 else { return false }
    guard link.account.member?.community_actor_id == member else { return true }
    var request = API.request("live/report", query: ["platform": "ios"], body: body)
    request.setValue(id.uuidString, forHTTPHeaderField: "X-Idempotency-Key")
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    do {
      let reply = try await link.send(request) { _ in false }
      if (500...599).contains(reply.status) { return true }
      guard (200...299).contains(reply.status) else { return false }
      return (try? JSONDecoder().decode(Receipt.self, from: reply.body))?.stored == false
    } catch { return true }
  }
}
