import Foundation

/// The texts of the result screen, taken from the Android strings.
enum ResultCopy {
  static func status(_ state: ResultState) -> ScanText {
    switch state.status {
    case .healthy: return ScanText("Healthy", "Здоровое")
    case .uncertainHealthy: return ScanText("Not sure it is healthy", "Не уверены, что здорово")
    case .disease: return ScanText("Disease detected", "Обнаружена болезнь")
    case .notAPlant: return ScanText("Not a plant", "Не растение")
    case .inconclusive: return ScanText("Scan inconclusive", "Результат неопределён")
    }
  }

  /// The paragraph under a rejection's headline.
  static func rejection(_ state: ResultState) -> [ScanText] {
    let retake = ScanText(
      "The image could not be accepted for diagnosis. Retake a sharp, well-lit photo with one leaf filling most of the frame.",
      "Снимок не удалось принять для диагностики. Сделайте резкое фото при хорошем освещении так, чтобы один лист занимал большую часть кадра.")
    switch state.reason {
    case "not_a_plant":
      return [
        ScanText(
          "The model couldn't find a plant leaf in this photo. Try retaking the picture so the leaf fills most of the frame, with steady hands and good lighting.",
          "Модель не нашла лист растения на фото. Попробуйте сделать снимок так, чтобы лист занимал большую часть кадра, при ровном освещении и без дрожания.")
      ]
    case "image_quality":
      return [retake, notice(.blurry).body]
    case "ood":
      return [retake, notice(.ood).body]
    default:
      return [retake]
    }
  }

  static let advisoryRetake = ScanText(
    "The photo might be blurry. Retake it with the leaf filling most of the frame.",
    "Фото может быть размытым. Переснимите его так, чтобы лист заполнял большую часть кадра.")

  static func advisory(_ advisory: ResultState.Advisory) -> ScanText {
    switch advisory {
    case .low: return ScanText("Low confidence", "Низкая уверенность")
    case .veryLow: return ScanText("Very low confidence", "Очень низкая уверенность")
    }
  }

  /// A warning card. `label` is the display name of a suspected class.
  static func notice(_ notice: ResultState.Notice, label: String = "") -> (
    title: ScanText, body: ScanText
  ) {
    switch notice {
    case .offline:
      return (
        ScanText("Offline scan", "Офлайн-скан"),
        ScanText(
          "Computed on your phone, offline - no server. Re-scan online for a more thorough diagnosis.",
          "Рассчитано на телефоне, офлайн - без сервера. Пересканируйте онлайн для более точного диагноза.")
      )
    case .blurry:
      return (
        ScanText("Photo is too blurry", "Снимок размытый"),
        ScanText(
          "We couldn't read the leaf clearly enough to trust a diagnosis. Hold the phone steady, wait for autofocus to lock, and try again.",
          "Не удалось разглядеть лист, чтобы поставить диагноз. Держите камеру неподвижно, дождитесь автофокуса и попробуйте снова.")
      )
    case .ood:
      return (
        ScanText("Doesn't look like a leaf", "Не похоже на лист"),
        ScanText(
          "This image didn't look like a plant leaf to the detector, so the result may be unreliable. Frame a single leaf filling most of the photo and try again.",
          "Детектору это изображение не показалось листом растения, поэтому результат может быть ненадёжным. Сфотографируйте один лист, заполняющий большую часть кадра, и попробуйте снова.")
      )
    case .uncertainSuspected:
      return (
        ScanText("Could be disease", "Возможно, болезнь"),
        ScanText(
          "The model is not sure the plant is healthy: it also picked up signs of {}. Check the alternatives below.",
          "Модель не уверена, что растение здорово: она также заметила признаки: {}. Проверьте альтернативные диагнозы ниже."
        ).filling(label)
      )
    case .suspected:
      return (
        ScanText("Possible problem spotted", "Замечена возможная проблема"),
        ScanText(
          "The plant looks mostly healthy, but the model also picked up signs of {}. Keep an eye on it and re-scan if it spreads.",
          "Растение выглядит в основном здоровым, но модель также заметила признаки: {}. Понаблюдайте и переснимите, если симптомы усилятся."
        ).filling(label)
      )
    case .uncertainHealthy:
      return (
        ScanText("Could be disease", "Возможно, болезнь"),
        ScanText(
          "The model is not confident that the plant is healthy. Please check the other candidates below, they may apply.",
          "Модель не уверена, что растение здорово. Проверьте другие варианты ниже, один из них может подойти.")
      )
    case .viralVariegation:
      return (
        ScanText("Could be natural variegation", "Возможно, это естественная пёстрость"),
        ScanText(
          "Colorful or mottled patterns on ornamental foliage (Calathea, Caladium, Coleus, Croton, Aglaonema) can closely resemble viral mosaic. If this is a variegated cultivar, the pattern may be perfectly normal: compare with a healthy leaf of the same plant and consider a second opinion before treating.",
          "Яркие или пятнистые узоры на декоративной листве (калатея, каладиум, колеус, кротон, аглаонема) легко спутать с вирусной мозаикой. Если это пёстрый сорт, рисунок может быть нормой: сравните со здоровым листом того же растения и спросите второе мнение, прежде чем лечить.")
      )
    }
  }

  /// The display name of a class key, also for the labels only the feedback path accepts.
  static func className(_ key: String, _ russian: Bool) -> String {
    if let pair = names[key] { return pair[russian ? 1 : 0] }
    switch key {
    case "edema": return russian ? "Эдема (отёчность)" : "Edema"
    case "sunburn_or_scorch": return russian ? "Солнечный ожог" : "Sunburn"
    case "other": return russian ? "Что-то другое" : "Something else"
    case "is_a_plant": return russian ? "Это растение" : "This is a plant"
    default: return key.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }

  static let confidence = ScanText("Confidence", "Уверенность")
  static let otherCandidates = ScanText("Other candidates", "Другие варианты")
  static let undecided = ScanText(
    "The model cannot rule out these as well:", "Модель не исключает и эти варианты:")
  static let about = ScanText("About this result", "Об этом результате")
  static let treatment = ScanText("Treatment", "Лечение")
  static let prevention = ScanText("Prevention", "Профилактика")
  static let careTitle = ScanText("Care plan", "План ухода")
  static let guide = ScanText("Read the full guide", "Открыть полное руководство")
  static let improve = ScanText("Improve with online analysis", "Улучшить онлайн-анализом")
  static let frontier = ScanText("Check with the larger model", "Проверить более мощной моделью")
  static let frontierUnavailable = ScanText(
    "The larger model is unavailable.", "Большая модель недоступна.")
  static let symptomChecker = ScanText(
    "Diagnose by symptoms", "Определить по симптомам")
  static let symptomCheckerHint = ScanText(
    "No clear photo? Answer a few questions instead.",
    "Нет чёткого фото? Ответьте на несколько вопросов.")
  static let addToGarden = ScanText("Add to garden", "В сад")
  static let newScan = ScanText("New scan", "Новый снимок")
  static let share = ScanText("Share", "Поделиться")
  static let askDoctor = ScanText("Ask AI Plant Doctor", "Спросить ИИ-врача растений")
  static let rechecking = ScanText("Checking again…", "Проверяем ещё раз…")
  static let rejectionHint = ScanText(
    "Try another photo of a single leaf in good light.",
    "Снимите один лист ещё раз при хорошем освещении.")
  static let photoOpen = ScanText("Open the photo full screen", "Открыть фото на весь экран")
  static let deleteScan = ScanText("Delete scan", "Удалить скан")
  static let deleteScanConfirm = ScanText(
    "This scan and its photo will be removed from this phone.",
    "Скан и его фото будут удалены с этого телефона.")
  static let cancel = ScanText("Cancel", "Отмена")
  static let delete = ScanText("Delete", "Удалить")
  static let done = ScanText("Done", "Готово")
  static let diagnosis = ScanText("Diagnosis", "Диагноз")
  static let connectToImprove = ScanText(
    "Connect to the internet to improve this scan.",
    "Подключитесь к интернету, чтобы улучшить этот скан.")
  static let demoOffline = ScanText(
    "Online checks are off in the demo.", "В демо онлайн-проверки отключены.")
  static let leafBoxes = ScanText("Detected leaves", "Найденные листья")
  static let toxicTitle = ScanText("Toxic to pets", "Токсично для питомцев")
  static let toxicBody = ScanText(
    "This species is reported toxic to {}. Keep out of reach and contact a vet on ingestion.",
    "Это растение токсично для: {}. Уберите подальше от животных, при отравлении - к ветеринару.")
  static let safeTitle = ScanText("Pet-safe", "Безопасно для питомцев")
  static let safeBody = ScanText(
    "No toxicity reports for cats or dogs against this species.",
    "Данных о токсичности для кошек и собак нет.")

  /// "cats and dogs" from the server's species list.
  static func animals(_ list: [String], _ russian: Bool) -> String {
    let words = list.map { word -> String in
      switch word.lowercased() {
      case "cats", "cat": return russian ? "кошек" : "cats"
      case "dogs", "dog": return russian ? "собак" : "dogs"
      case "horses", "horse": return russian ? "лошадей" : "horses"
      default: return word
      }
    }
    return words.joined(separator: ", ")
  }
}

/// The texts of the scanner screen.
enum ScanCopy {
  static let blurryTitle = ScanText("Blurry photo, continue anyway?", "Размытое фото. Продолжить?")
  static let blurryBody = ScanText(
    "The leaf looks out of focus. The diagnosis may be unreliable.",
    "Лист выглядит нерезким. Диагноз может быть ненадёжным.")
  static let blurryContinue = ScanText("Analyze anyway", "Всё равно анализировать")
  static let blurryRetake = ScanText("Choose another photo", "Выбрать другое фото")
  static let framingTitle = ScanText("Frame one leaf", "Снимите один лист")
  static let framingTips = [
    ScanText("The leaf fills most of the frame", "Лист занимает большую часть кадра"),
    ScanText("Even daylight, no flash glare", "Ровный дневной свет, без бликов вспышки"),
    ScanText("Hold steady until the focus locks", "Держите телефон ровно, пока не сработает фокус"),
  ]
  static let identifyHint = ScanText(
    "Not sure what the plant is? The photo is sent to a plant identification service.",
    "Не знаете, что за растение? Фото отправится сервису определения растений.")
  static let identifyNotPlant = ScanText(
    "This does not look like a plant, so no species was searched.",
    "Это не похоже на растение, поэтому вид не искали.")
  static let identifyUnavailable = ScanText(
    "Species identification is not available right now.",
    "Определение вида сейчас недоступно.")
  static let analyzing = ScanText("Analyzing…", "Анализируем…")
}
