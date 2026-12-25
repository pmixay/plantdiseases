import Foundation

/// The network, the clock and the account behind a live scan's upload.
@MainActor
struct LeafNetwork: LeafLink {
  let session: Session

  var account: AccountPhase { session.phase }

  func token(_ fresh: Bool) async -> String? { await API.token?(fresh) }

  func sleep(_ seconds: Int) async throws { try await Task.sleep(for: .seconds(seconds)) }

  func send(_ request: URLRequest, line: (Data) throws -> Bool) async throws -> LeafReply {
    let (bytes, response) = try await URLSession.shared.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw APIError.invalid }
    var reply = LeafReply(status: http.statusCode, header: { http.value(forHTTPHeaderField: $0) })
    let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
    if http.statusCode == 200 && type.hasPrefix("application/x-ndjson") {
      for try await text in Self.lines(bytes) {
        if try line(text) { break }
      }
    } else {
      reply.body = try await Self.whole(bytes)
    }
    return reply
  }

  /// The bytes are read away from the main actor, which only sees whole lines.
  private nonisolated static func lines(_ bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { stream in
      let reading = Task.detached {
        do {
          var buffer = LeafLines()
          for try await byte in bytes {
            if let line = try buffer.add(byte) { stream.yield(line) }
          }
          stream.finish()
        } catch { stream.finish(throwing: error) }
      }
      stream.onTermination = { _ in reading.cancel() }
    }
  }

  private nonisolated static func whole(_ bytes: URLSession.AsyncBytes) async throws -> Data {
    var body = Data()
    for try await byte in bytes {
      guard body.count < 8 * LeafLines.limit else { throw APIError.invalid }
      body.append(byte)
    }
    return body
  }
}

extension Session {
  func sendLeafReports(_ archive: LeafArchive, saved: UUID? = nil, owner: String? = nil, confirmed: Bool = false) {
    guard !demo, let actor = member?.actorID, saved == nil || owner == actor else { return }
    Task {
      var allowed = confirmed
      if saved != nil && !allowed { allowed = await leafAdmin() }
      let key = Aqua.sha256(Data(actor.utf8))
      await LeafReports.deliver(archive, link: LeafNetwork(session: self), member: actor, owner: key,
                                demo: demo, saved: saved, confirmed: allowed)
    }
  }
}
