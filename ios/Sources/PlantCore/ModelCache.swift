import Foundation

/// A verified install stays selected until its replacement has passed the model probe.
/// The installer serializes writers. Readers only follow an atomically published UUID.
struct ModelCache {
  let directory: URL
  private let files = FileManager.default
  init(directory: URL) { self.directory = directory }
  private var pointer: URL { directory.appendingPathComponent("active") }

  var active: URL? {
    guard let id = try? String(contentsOf: pointer, encoding: .utf8), UUID(uuidString: id) != nil
    else { return nil }
    return directory.appendingPathComponent(id, isDirectory: true)
  }

  func remove() throws {
    if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
  }

  func install<T>(digest: String, build: (URL) async throws -> Void,
                  load: (URL) async throws -> T) async throws -> T {
    if let folder = active,
      let key = try? String(contentsOf: folder.appendingPathComponent("digest"), encoding: .utf8),
      key == digest, let cached = try? await load(folder) {
      return cached
    }
    try Task.checkCancellation()
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    var protection: Data.WritingOptions = []
    #if os(iOS)
    var root = directory
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try root.setResourceValues(attributes)
    protection.insert(.completeFileProtectionUntilFirstUserAuthentication)
    #endif
    let id = UUID().uuidString
    let stage = directory.appendingPathComponent(id, isDirectory: true)
    try files.createDirectory(at: stage, withIntermediateDirectories: false)
    var published = false
    defer { if !published { try? files.removeItem(at: stage) } }
    try await build(stage)
    let result = try await load(stage)
    try Task.checkCancellation()
    try Data(digest.utf8).write(to: stage.appendingPathComponent("digest"), options: protection)
    try Data(id.utf8).write(to: pointer, options: protection.union(.atomic))
    published = true
    for name in (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
      where name != id && UUID(uuidString: name) != nil {
      try? files.removeItem(at: directory.appendingPathComponent(name))
    }
    return result
  }
}
