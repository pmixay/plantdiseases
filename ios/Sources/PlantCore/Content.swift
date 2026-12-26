import Foundation

/// Class key to display names (English, Russian) for the nine classes of the head.
let names: [String: [String]] = [
  "healthy": ["Healthy", "Здоровое растение"], "leaf_spot": ["Leaf spot", "Пятнистость листьев"],
  "gray_mold_botrytis": ["Gray mold", "Серая гниль"],
  "pests": ["Sap-sucking pests", "Сосущие вредители"],
  "leaf_scorch_underwatering": ["Leaf scorch", "Краевой ожог"],
  "nutrient_deficiency": ["Nutrient deficiency", "Дефицит питания"],
  "powdery_mildew": ["Powdery mildew", "Мучнистая роса"],
  "viral_disease": ["Viral disease", "Вирусное заболевание"],
  "not_a_plant": ["Not a plant", "Не растение"],
]

extension Diagnosis {
  /// The headline of a result. The texts of the rejections are read by the UI test.
  func title(_ ru: Bool) -> String {
    if let reason {
      if reason == "not_a_plant" { return ru ? "Не растение" : "Not a plant" }
      if reason == "image_quality" { return ru ? "Снимок размыт" : "Blurry photo" }
      return ru ? "Результат не определён" : "Inconclusive result"
    }
    let name = ru ? disease_name_ru : disease_name
    if let name, !name.isEmpty { return name }
    return names[class_name ?? ""]?[ru ? 1 : 0] ?? "-"
  }
}

struct AndroidContent: Decodable {
  struct Question: Decodable, Identifiable {
    struct Option: Decodable, Identifiable {
      let id, label: String
    }
    let id, label: String
    let options: [Option]
  }
  struct Card: Decodable {
    let descriptionEn, descriptionRu: String
    let treatmentEn, treatmentRu, preventionEn, preventionRu: [String]
    let days, follow: Int
    let light, humidity, actionEn, actionRu: String
  }
  func label(_ key: String, ru: Bool) -> String {
    labels[ru ? 1 : 0]["symptom_" + key] ?? key
  }
  let questions: [Question]
  let labels: [[String: String]]
  let cards: [String: Card]
}

struct SymptomReply: Decodable {
  struct Match: Decodable, Identifiable {
    let rank: Int
    var id: Int { rank }
    let name_en, name_ru, description, description_ru: String
    let treatment, treatment_ru, prevention, prevention_ru: [String]
    var `class`: String?
    var score: Float?
    var confidence: Float?
  }
  let results: [Match]
  let low_confidence: Bool
  var answered: Int?
}
