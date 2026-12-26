import Foundation

/// One page of the disease guide: a class of the head, with its bundled photo.
struct GuideTopic: Identifiable, Equatable {
  enum Category: Int, CaseIterable {
    case diseases, pests, care, healthy
    var title: ScanText {
      switch self {
      case .diseases: return ScanText("Diseases", "Болезни")
      case .pests: return ScanText("Pests", "Вредители")
      case .care: return ScanText("Care problems", "Ошибки ухода")
      case .healthy: return ScanText("Healthy plant", "Здоровое растение")
      }
    }
  }

  let id: String
  /// The name of the bundled photo in the app resources.
  var photoName: String { id + ".jpg" }
  var category: Category {
    switch id {
    case "pests": return .pests
    case "leaf_scorch_underwatering", "nutrient_deficiency": return .care
    case "healthy": return .healthy
    default: return .diseases
    }
  }
  func name(_ russian: Bool) -> String { names[id]?[russian ? 1 : 0] ?? id }
}

enum GuideTopics {
  /// Every class of the head except the rejection head, in the order of the class list.
  static var all: [GuideTopic] {
    Diagnosis.labels.filter { $0 != "not_a_plant" }.map { GuideTopic(id: $0) }
  }

  static func topic(forClass key: String?) -> GuideTopic? {
    guard let key, key != "not_a_plant", Diagnosis.labels.contains(key) else { return nil }
    return GuideTopic(id: key)
  }

  static func grouped() -> [(category: GuideTopic.Category, topics: [GuideTopic])] {
    GuideTopic.Category.allCases.compactMap { category in
      let topics = all.filter { $0.category == category }
      return topics.isEmpty ? nil : (category: category, topics: topics)
    }
  }

  /// A topic matches when the query is part of its name, description, advice or care texts
  /// in the current language. A query under two characters matches everything.
  static func search(_ query: String, russian: Bool, content: AndroidContent?) -> [GuideTopic] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard needle.count >= 2 else { return all }
    return all.filter { topic in
      var haystack = [topic.name(russian)]
      if let card = content?.cards[topic.id] {
        haystack.append(russian ? card.descriptionRu : card.descriptionEn)
        haystack.append(contentsOf: russian ? card.treatmentRu : card.treatmentEn)
        haystack.append(contentsOf: russian ? card.preventionRu : card.preventionEn)
        haystack.append(russian ? card.actionRu : card.actionEn)
      }
      return haystack.contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
  }
}
