import Foundation

/// The text a shared result carries next to the photo: the verdict, the score and the first
/// advice, no account or location.
enum ShareText {
  static func make(_ d: Diagnosis, russian: Bool) -> String {
    var lines = [d.title(russian)]
    if d.reason == nil, d.confidence != nil {
      lines[0] += " (\(d.percent)%)"
    }
    if let name = d.species?.best?.scientific_name, !name.isEmpty { lines.append(name) }
    let steps = (russian ? d.treatment_ru : d.treatment) ?? []
    if d.reason == nil, !d.isHealthyVerdict, let first = steps.first { lines.append(first) }
    lines.append("PlantDiseases")
    return lines.joined(separator: "\n")
  }
}
