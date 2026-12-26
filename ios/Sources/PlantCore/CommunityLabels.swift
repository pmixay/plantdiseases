import Foundation

/// Labels of the community screens, worded as the Android strings
/// (`strings_forum.xml`, `util/DiseaseLabels.kt`, `ForumUi.kt`).
enum ForumLabels {
  /// Diagnosis tags offered on posts and answers, in Android's order. All are labels the
  /// server accepts (`FEEDBACK_ALLOWED_CORRECTIONS`).
  static let diagnosisKeys = [
    "pests", "powdery_mildew", "gray_mold_botrytis", "leaf_spot", "leaf_scorch_underwatering",
    "nutrient_deficiency", "viral_disease", "edema", "sunburn_or_scorch", "healthy",
    "not_a_plant", "other",
  ]

  static func condition(_ key: String?) -> Phrase {
    guard let key, !key.isEmpty else { return Phrase("Not sure", "Не знаю") }
    switch key {
    case "healthy": return Phrase("Healthy Plant", "Здоровое растение")
    case "powdery_mildew": return Phrase("Powdery Mildew", "Мучнистая роса")
    case "gray_mold_botrytis": return Phrase("Gray Mold (Botrytis)", "Серая гниль (ботритис)")
    case "leaf_spot": return Phrase("Leaf Spot", "Пятнистость листьев")
    case "pests": return Phrase("Sap-sucking Pests", "Сосущие вредители")
    case "mealybug", "mealybugs": return Phrase("Mealybugs", "Мучнистые червецы")
    case "scale", "scale_insects": return Phrase("Scale Insects", "Щитовки")
    case "viral_disease": return Phrase("Viral Disease", "Вирусное заболевание")
    case "edema": return Phrase("Edema (Oedema)", "Эдема (отёчность)")
    case "sunburn_or_scorch": return Phrase("Sunburn / Light Scorch", "Солнечный ожог")
    case "leaf_scorch_underwatering":
      return Phrase("Leaf Scorch (Under-watering)", "Краевой ожог (недолив)")
    case "nutrient_deficiency": return Phrase("Nutrient Deficiency", "Дефицит питания")
    case "not_a_plant": return Phrase("Not a Plant", "Не растение")
    case "other": return Phrase("Something else", "Что-то другое")
    case "is_a_plant": return Phrase("It is a plant", "Это растение")
    default:
      let words = key.replacingOccurrences(of: "_", with: " ")
      return Phrase(words.prefix(1).uppercased() + words.dropFirst(), words)
    }
  }

  static func space(_ slug: String?, in spaces: [ForumSpace]) -> Phrase {
    let slug = slug ?? "general"
    if let space = spaces.first(where: { $0.slug == slug }) {
      let en = space.name_en ?? slug
      let ru = (space.name_ru?.isEmpty == false ? space.name_ru : nil) ?? en
      return Phrase(en, ru)
    }
    let words = slug.replacingOccurrences(of: "_", with: " ")
    let name = words.prefix(1).uppercased() + words.dropFirst()
    return Phrase(name, name)
  }

  /// What a post's title is made of; a shared scan may have none (Android
  /// `ForumUi.postTitle`). The screen words the fallbacks from Android's strings.
  enum TitleSource: Equatable {
    case text(String)
    /// "Is the AI right? It says ..." with this condition key.
    case scanFallback(String)
    /// The kind's own name ("Question", "Tip"...), by its kind key.
    case kind(String)
  }

  static func titleSource(_ post: ForumPost) -> TitleSource {
    let title = (post.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty { return .text(title) }
    if post.postKind == "scan", let disease = post.ai?.disease, !disease.isEmpty {
      return .scanFallback(disease)
    }
    return .kind(post.postKind)
  }

  /// PlantVision's verdict on a post: the condition key and the whole percent.
  static func verdict(_ ai: ForumAIVerdict?) -> (disease: String, percent: Int)? {
    guard let ai, !ai.disease.isEmpty else { return nil }
    return (ai.disease, percent(ai.confidence))
  }

  /// A confidence as a whole percent, rounded down as Android's `toInt()` does.
  static func percent(_ confidence: Double?) -> Int {
    Int(((confidence ?? 0) * 100).rounded(.down))
  }

  /// A post's state pill. The screen takes its text, icon and colours from Android.
  enum Status: String {
    case solved, urgent, unanswered, pinned, locked, hidden
  }

  /// Feed order of importance (Android `ForumViews.feedStatus`): solved, urgent, waiting
  /// for a first answer, pinned.
  static func feedStatus(_ post: ForumPost) -> Status? {
    if post.solved == true { return .solved }
    if post.urgent == true { return .urgent }
    if (post.answer_count ?? 0) == 0 && ["question", "scan"].contains(post.postKind) {
      return .unanswered
    }
    if post.pinned == true { return .pinned }
    return nil
  }

  /// Thread header: moderation states first (Android `ForumViews.threadStatus`).
  static func threadStatus(_ post: ForumPost) -> Status? {
    if post.solved == true { return .solved }
    if post.locked == true { return .locked }
    if post.state == "hidden" { return .hidden }
    if post.urgent == true { return .urgent }
    return nil
  }

  /// Whether the card invites an answer (Android's Help button).
  static func needsHelp(_ post: ForumPost) -> Bool {
    ["question", "scan"].contains(post.postKind) && post.solved != true && post.locked != true
      && (post.answer_count ?? 0) == 0 && !post.mine
  }

  // MARK: shared scans

  static func place(_ item: CommunityScanItem, ru: Bool) -> String {
    let city = (item.city?.isEmpty == false ? item.city : item.region) ?? ""
    let country = (ru ? item.country_name_ru : item.country_name_en) ?? item.country ?? ""
    return [city, country].filter { !$0.isEmpty }.joined(separator: ", ")
  }
}
