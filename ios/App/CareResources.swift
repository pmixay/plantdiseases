import SwiftUI

// The Android resources of the care area by key: the reminder presets (ReminderPresets.kt),
// the lunar phases, signs, tasks and plant categories (LunarCalendarView), and the date
// patterns the care screens use. Each table names its resources as literals so the resource
// name test checks them.

extension Store {
  /// A reminder preset's name (`ReminderPresets.presets[].labelRes`). Unknown types are the
  /// generic bell, as on Android.
  func careReminderName(_ key: String?) -> String {
    switch key {
    case "watering": return r("reminder_watering")
    case "fertilize": return r("reminder_fertilize")
    case "check": return r("reminder_check")
    case "mist": return r("reminder_preset_mist")
    case "rotate": return r("reminder_preset_rotate")
    case "repot": return r("reminder_preset_repot")
    case "prune": return r("reminder_preset_prune")
    case "clean": return r("reminder_preset_clean")
    case "light": return r("reminder_preset_light")
    case "humidity": return r("reminder_preset_humidity")
    case "temperature": return r("reminder_preset_temperature")
    case "treatment": return r("task_type_treatment")
    default: return r("reminder_preset_custom")
    }
  }

  func lunarPhaseName(_ phase: LunarCalendar.Phase) -> String {
    switch phase {
    case .new: return r("moon_new")
    case .waxingCrescent: return r("moon_waxing_crescent")
    case .firstQuarter: return r("moon_first_quarter")
    case .waxingGibbous: return r("moon_waxing_gibbous")
    case .full: return r("moon_full")
    case .waningGibbous: return r("moon_waning_gibbous")
    case .lastQuarter: return r("moon_last_quarter")
    case .waningCrescent: return r("moon_waning_crescent")
    }
  }

  func lunarZodiacName(_ zodiac: LunarCalendar.Zodiac) -> String {
    switch zodiac {
    case .aries: return r("zodiac_aries")
    case .taurus: return r("zodiac_taurus")
    case .gemini: return r("zodiac_gemini")
    case .cancer: return r("zodiac_cancer")
    case .leo: return r("zodiac_leo")
    case .virgo: return r("zodiac_virgo")
    case .libra: return r("zodiac_libra")
    case .scorpio: return r("zodiac_scorpio")
    case .sagittarius: return r("zodiac_sagittarius")
    case .capricorn: return r("zodiac_capricorn")
    case .aquarius: return r("zodiac_aquarius")
    case .pisces: return r("zodiac_pisces")
    }
  }

  func lunarTaskName(_ task: LunarCalendar.Task) -> String {
    switch task {
    case .planting: return r("lunar_task_planting")
    case .repotting: return r("lunar_task_repotting")
    case .feeding: return r("lunar_task_feeding")
    case .watering: return r("lunar_task_watering")
    case .pruning: return r("lunar_task_pruning")
    }
  }

  func lunarCategoryName(_ category: PlantCategory) -> String {
    switch category {
    case .fruiting: return r("lunar_cat_fruiting")
    case .root: return r("lunar_cat_root")
    case .leafy: return r("lunar_cat_leafy")
    case .flowering: return r("lunar_cat_flowering")
    case .succulent: return r("lunar_cat_succulent")
    case .foliage: return r("lunar_cat_foliage")
    case .herb: return r("lunar_cat_herb")
    }
  }

  /// The legend word of a rating (plural adjective), also the cell's spoken rating.
  func lunarRatingLegend(_ rating: LunarCalendar.Rating) -> String {
    switch rating {
    case .good: return r("lunar_legend_good")
    case .neutral: return r("lunar_legend_neutral")
    case .bad: return r("lunar_legend_bad")
    }
  }

  /// A date in the app's language with an Android date pattern (`d MMMM`, `LLLL yyyy`).
  func careDate(_ date: Date, pattern: String) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: locale)
    format.dateFormat = pattern
    return format.string(from: date)
  }

  /// "18 August" / "18 августа" (Android's `d MMMM`, the genitive month in Russian).
  func careDayMonth(_ date: Date) -> String { careDate(date, pattern: "d MMMM") }

  /// "August 2026" / "Август 2026", first letter upper case (Android's `LLLL yyyy`).
  func careMonthTitle(_ date: Date) -> String {
    let text = careDate(date, pattern: "LLLL yyyy")
    return text.prefix(1).uppercased() + text.dropFirst()
  }

  /// The time of day as the app's language writes it (DateFormat.getTimeFormat).
  func careTime(_ date: Date) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: locale)
    format.dateStyle = .none
    format.timeStyle = .short
    return format.string(from: date)
  }
}

/// A reminder preset's icon (`ReminderPresets.presets[].iconRes`); a treatment step uses
/// `ic_treatment`. Unknown types are the bell.
func careReminderIcon(_ key: String?, size: CGFloat) -> Icon {
  switch key {
  case "watering": return Icon("ic_watering", size: size)
  case "fertilize": return Icon("ic_fertilize", size: size)
  case "check": return Icon("ic_care", size: size)
  case "mist": return Icon("ic_mist", size: size)
  case "rotate": return Icon("ic_rotate", size: size)
  case "repot": return Icon("ic_repot", size: size)
  case "prune": return Icon("ic_prune", size: size)
  case "clean": return Icon("ic_clean", size: size)
  case "light": return Icon("ic_light", size: size)
  case "humidity": return Icon("ic_humidity", size: size)
  case "temperature": return Icon("ic_temperature", size: size)
  case "treatment": return Icon("ic_treatment", size: size)
  default: return Icon("ic_bell", size: size)
  }
}

func lunarZodiacIcon(_ zodiac: LunarCalendar.Zodiac, size: CGFloat) -> Icon {
  switch zodiac {
  case .aries: return Icon("ic_zodiac_aries", size: size)
  case .taurus: return Icon("ic_zodiac_taurus", size: size)
  case .gemini: return Icon("ic_zodiac_gemini", size: size)
  case .cancer: return Icon("ic_zodiac_cancer", size: size)
  case .leo: return Icon("ic_zodiac_leo", size: size)
  case .virgo: return Icon("ic_zodiac_virgo", size: size)
  case .libra: return Icon("ic_zodiac_libra", size: size)
  case .scorpio: return Icon("ic_zodiac_scorpio", size: size)
  case .sagittarius: return Icon("ic_zodiac_sagittarius", size: size)
  case .capricorn: return Icon("ic_zodiac_capricorn", size: size)
  case .aquarius: return Icon("ic_zodiac_aquarius", size: size)
  case .pisces: return Icon("ic_zodiac_pisces", size: size)
  }
}

func lunarTaskIcon(_ task: LunarCalendar.Task, size: CGFloat) -> Icon {
  switch task {
  case .planting: return Icon("ic_garden", size: size)
  case .repotting: return Icon("ic_repot", size: size)
  case .feeding: return Icon("ic_fertilize", size: size)
  case .watering: return Icon("ic_watering", size: size)
  case .pruning: return Icon("ic_prune", size: size)
  }
}

/// The soft fill of a day cell and the legend dot (`bg_lunar_day_good/neutral/bad`), shared
/// by the lunar grid (rating) and the care grid (done, pending, overdue).
func lunarDayFill(_ rating: LunarCalendar.Rating) -> Color {
  switch rating {
  case .good: return tone("lunar_good_bg")
  case .neutral: return tone("lunar_neutral_bg")
  case .bad: return tone("lunar_bad_bg")
  }
}

/// The day number's colour on that fill (`lunar_*_fg`).
func lunarDayInk(_ rating: LunarCalendar.Rating) -> Color {
  switch rating {
  case .good: return tone("lunar_good_fg")
  case .neutral: return tone("lunar_neutral_fg")
  case .bad: return tone("lunar_bad_fg")
  }
}
