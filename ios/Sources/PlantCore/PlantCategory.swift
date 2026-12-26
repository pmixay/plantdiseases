import Foundation

// Port of Android util/PlantCategory.kt: lunar-gardening and feeding category of a plant,
// guessed from its free-text species. The plant set is open-ended, so this is a best-effort
// classifier with a safe default (foliage houseplants), never a lookup that can fail.

enum PlantCategory: CaseIterable, Hashable {
  case fruiting, root, leafy, flowering, succulent, foliage, herb

  func name(ru: Bool) -> String {
    switch self {
    case .fruiting: return ru ? "плодовых" : "fruiting plants"
    case .root: return ru ? "корнеплодов" : "root crops"
    case .leafy: return ru ? "зелени" : "leafy greens"
    case .flowering: return ru ? "цветущих" : "flowering plants"
    case .succulent: return ru ? "суккулентов и кактусов" : "succulents and cacti"
    case .foliage: return ru ? "декоративно-лиственных" : "foliage houseplants"
    case .herb: return ru ? "пряных трав" : "herbs"
    }
  }
}

enum PlantCategoryClassifier {
  static func classify(scientific: String?, common: String?) -> PlantCategory {
    if let binomial = binomial(scientific), let hit = binomialOverrides[binomial] { return hit }
    if let genus = normalize(scientific).first, let hit = genusMap[genus] { return hit }
    let tokens = normalize(common) + normalize(scientific)
    for category in priority {
      let stems = keywords[category] ?? []
      if tokens.contains(where: { token in stems.contains { token.hasPrefix($0) } }) {
        return category
      }
    }
    return .foliage
  }

  /// Lowercase, ё becomes е, every non-letter becomes a space, tokens under three characters
  /// are dropped.
  static func normalize(_ raw: String?) -> [String] {
    guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    var cleaned = ""
    for scalar in raw.lowercased().replacingOccurrences(of: "ё", with: "е").unicodeScalars {
      let letter = (97...122).contains(scalar.value) || (0x430...0x44F).contains(scalar.value)
      cleaned.unicodeScalars.append(letter ? scalar : " ")
    }
    return cleaned.split(separator: " ").map(String.init).filter { $0.count >= 3 }
  }

  /// "genus species", or nil with fewer than two tokens.
  static func binomial(_ scientific: String?) -> String? {
    let tokens = normalize(scientific)
    return tokens.count < 2 ? nil : tokens[0] + " " + tokens[1]
  }

  private static let priority: [PlantCategory] = [
    .succulent, .herb, .root, .leafy, .fruiting, .flowering,
  ]

  static let binomialOverrides: [String: PlantCategory] = [
    "solanum tuberosum": .root,
    "allium schoenoprasum": .herb,
    "allium sativum": .root,
    "brassica oleracea": .leafy,
    "beta vulgaris": .root,
    "ficus carica": .fruiting,
    "dracaena trifasciata": .succulent,
    "kalanchoe blossfeldiana": .succulent,
  ]
  static let genusMap: [String: PlantCategory] = {
    var map = [String: PlantCategory]()
    for genus in [
      "solanum", "lycopersicon", "capsicum", "cucumis", "cucurbita", "citrullus",
      "fragaria", "citrus", "physalis", "passiflora", "vitis", "musa",
      "coffea", "punica", "olea", "persea", "pisum", "phaseolus",
      "zea",
    ] { map[genus] = .fruiting }
    for genus in [
      "daucus", "raphanus", "pastinaca", "allium", "zingiber", "curcuma",
      "manihot", "beta", "armoracia", "helianthus",
    ] { map[genus] = .root }
    for genus in [
      "lactuca", "spinacia", "brassica", "eruca", "cichorium", "valerianella",
      "nasturtium", "rumex",
    ] { map[genus] = .leafy }
    for genus in [
      "ocimum", "mentha", "thymus", "rosmarinus", "salvia", "petroselinum",
      "anethum", "coriandrum", "origanum", "melissa", "lavandula", "artemisia",
      "satureja", "levisticum", "stevia",
    ] { map[genus] = .herb }
    for genus in [
      "echeveria", "aloe", "haworthia", "haworthiopsis", "crassula", "sedum",
      "sempervivum", "kalanchoe", "agave", "gasteria", "euphorbia", "opuntia",
      "mammillaria", "gymnocalycium", "echinocactus", "echinopsis", "ferocactus", "cereus",
      "schlumbergera", "rhipsalis", "lithops", "portulacaria", "pachyphytum", "graptopetalum",
      "adenium", "pachypodium", "sansevieria", "aeonium", "senecio",
    ] { map[genus] = .succulent }
    for genus in [
      "phalaenopsis", "dendrobium", "cattleya", "cymbidium", "oncidium", "paphiopedilum",
      "saintpaulia", "streptocarpus", "anthurium", "spathiphyllum", "begonia", "pelargonium",
      "geranium", "rosa", "hibiscus", "gardenia", "jasminum", "camellia",
      "clivia", "hippeastrum", "cyclamen", "primula", "chrysanthemum", "gerbera",
      "rhododendron", "bougainvillea", "fuchsia", "impatiens", "hoya", "tulipa",
      "narcissus", "crocus", "lilium", "sinningia", "plumeria", "stephanotis",
    ] { map[genus] = .flowering }
    for genus in [
      "monstera", "philodendron", "epipremnum", "scindapsus", "ficus", "dracaena",
      "chlorophytum", "calathea", "goeppertia", "maranta", "aglaonema", "dieffenbachia",
      "syngonium", "zamioculcas", "alocasia", "colocasia", "caladium", "peperomia",
      "pilea", "tradescantia", "nephrolepis", "asplenium", "adiantum", "pteris",
      "platycerium", "howea", "chamaedorea", "dypsis", "yucca", "schefflera",
      "fatsia", "hedera", "cissus", "aspidistra", "fittonia", "hypoestes",
      "ctenanthe", "stromanthe",
    ] { map[genus] = .foliage }
    return map
  }()
  static let keywords: [PlantCategory: [String]] = [
    .succulent: [
      "succulent", "cact", "cacti", "aloe", "jade", "eche",
      "hawor", "agave", "sedum", "stonecrop", "houseleek", "kalanchoe",
      "lithop", "суккулент", "кактус", "алоэ", "толстянк", "денежн",
      "эхевери", "хавор", "агав", "очиток", "молодил", "каланхоэ",
      "щучий", "тёщин", "тещин", "декабрист", "молочай", "литопс",
    ],
    .herb: [
      "basil", "mint", "thyme", "rosemary", "sage", "parsley",
      "dill", "cilantro", "coriander", "oregano", "marjoram", "balm",
      "lavender", "tarragon", "chive", "savory", "lovage", "stevia",
      "herb", "базилик", "мята", "мяты", "тимьян", "чабрец",
      "розмарин", "шалфей", "петрушк", "укроп", "кинза", "кориандр",
      "орегано", "майоран", "мелисс", "лаванд", "эстрагон", "тархун",
      "шнитт", "чабер", "зелень", "прян",
    ],
    .root: [
      "carrot", "beet", "radish", "potato", "turnip", "parsnip",
      "onion", "garlic", "shallot", "leek", "ginger", "turmeric",
      "celeriac", "rutabaga", "swede", "horseradish", "cassava", "tuber",
      "taro", "морков", "свёкл", "свекл", "редис", "редьк",
      "картоф", "репа", "пастернак", "чеснок", "порей", "имбир",
      "куркум", "брюкв", "хрен", "батат", "топинамбур", "клубнелук",
    ],
    .leafy: [
      "lettuce", "spinach", "cabbage", "kale", "chard", "arugula",
      "rocket", "chicory", "endive", "choy", "choi", "mizuna",
      "watercress", "sorrel", "microgreen", "salad", "collard", "broccoli",
      "cauliflower", "салат", "шпинат", "капуст", "кейл", "мангольд",
      "руккол", "цикори", "эндиви", "кресс", "щавел", "микрозелен",
      "брокколи", "цветна",
    ],
    .fruiting: [
      "tomato", "pepper", "chili", "chilli", "cucumber", "eggplant",
      "aubergine", "zucchini", "courgette", "squash", "pumpkin", "melon",
      "watermelon", "strawberry", "bean", "peas", "corn", "maize",
      "citrus", "lemon", "lime", "orange", "mandarin", "tangerine",
      "grapefruit", "banana", "pomegranate", "avocado", "coffee", "grape",
      "passion", "томат", "помидор", "перец", "чили", "огур",
      "баклажан", "кабач", "цуккини", "тыкв", "дын", "арбуз",
      "клубник", "земляник", "фасол", "горох", "кукуруз", "цитрус",
      "лимон", "лайм", "апельсин", "мандарин", "грейпфрут", "банан",
      "инжир", "гранат", "авокадо", "кофе", "виноград", "маракуй",
    ],
    .flowering: [
      "orchid", "violet", "anthurium", "peace", "begonia", "geranium",
      "pelargonium", "rose", "hibiscus", "gardenia", "jasmine", "camellia",
      "clivia", "amaryllis", "cyclamen", "primrose", "chrysanthemum", "gerbera",
      "azalea", "bougainvillea", "fuchsia", "impatiens", "tulip", "daffodil",
      "crocus", "lily", "bloom", "flower", "орхиде", "фаленопсис",
      "фиалк", "сенполи", "антуриум", "спатифиллум", "бегони", "геран",
      "пеларгони", "роза", "розы", "гибискус", "гардени", "жасмин",
      "камели", "кливи", "амариллис", "гиппеаструм", "цикламен", "примул",
      "хризантем", "гербер", "азали", "бугенвилле", "фукси", "бальзамин",
      "хойя", "тюльпан", "нарцисс", "крокус", "лили", "цвету",
    ],
  ]
}
