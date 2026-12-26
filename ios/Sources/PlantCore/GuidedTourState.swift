import Foundation

/// Local example state. No reference to live camera, network, garden or community models.
struct GuidedTourState: Equatable {
  enum Page: Int, CaseIterable {
    case welcome, camera, result, doctor, advice, room, garden, draft, thread

    var progress: Int {
      switch self {
      case .welcome: return 0
      case .camera, .result: return 1
      case .doctor, .advice: return 2
      case .room, .garden: return 3
      case .draft: return 4
      case .thread: return 5
      }
    }
  }
  enum Topic: CaseIterable, Equatable { case general, pests, fungus }
  var page: Page = .welcome
  var alternate = false
  var water = false
  var study = false
  var gardenOpen = false
  var tip = false
  var topic: Topic = .general
  var condition: String?
  var extraPhoto = false
  var secondReply = false

  @discardableResult
  mutating func next() -> Bool {
    guard let next = Page(rawValue: page.rawValue + 1) else { return false }
    page = next
    return true
  }

  mutating func back() {
    if let previous = Page(rawValue: page.rawValue - 1) { page = previous }
  }
}
