import Foundation

extension LeafRecord {
  /// The scan as the garden sheet and the plant doctor take one: its main finding and species,
  /// with what only a live scan knows. The server passes short lower-case tokens on to the
  /// doctor, and only in `warnings`. Nil without a verdict, as for a photo nobody could judge.
  var asScan: Scan? {
    let summary = summary
    guard let main = summary.main, var finding = main.answer else { return nil }
    finding.warnings = [
      "live_scan_of_several_leaves",
      "leaves_with_this_finding:\(summary.share)_of_\(summary.checked)",
      summary.unresolved > 0 ? "leaves_not_judged:\(summary.unresolved)" : nil,
      LeafBand.affected(rows).map { "damage_mostly_on:" + ["upper", "middle", "lower"][$0] + "_leaves" },
      main.certain ? nil : "finding_not_certain",
    ].compactMap { $0 }
    if species != nil || common != nil {
      finding.species = Diagnosis.Species(best: .init(scientific_name: species, common_name: common))
    }
    return Scan(id: id, date: date, plantID: plant, result: finding)
  }
}
