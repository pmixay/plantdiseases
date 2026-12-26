import Foundation

/// The numbers of the helper profile (`HelperProfileActivity`): the level bar, each
/// achievement's badge state and progress, and which discount line applies.
enum HelperProgress {
  static let full = 100

  /// The level bar in percent: full at the highest level.
  static func levelPercent(leaves: Int, next: Int?) -> Int {
    guard let next else { return full }
    return min(full, max(0, leaves * full / max(1, next)))
  }

  /// How a badge is drawn: gold when every tier is done, green once one is, grey before.
  enum Badge: Equatable {
    case complete, earned, locked
  }

  static func badge(_ item: AchievementProgress) -> Badge {
    let tiers = item.tiers ?? []
    let earned = item.earned_tiers ?? 0
    if !tiers.isEmpty && earned >= tiers.count { return .complete }
    return earned > 0 ? .earned : .locked
  }

  /// The first tier not yet awarded, nil when all are.
  static func nextTier(_ item: AchievementProgress) -> AchievementTier? {
    (item.tiers ?? []).first { $0.awarded_at == nil }
  }

  /// Progress toward the next tier in percent; full when every tier is awarded.
  static func percent(_ item: AchievementProgress) -> Int {
    guard let next = nextTier(item) else { return full }
    return min(item.value ?? 0, next.threshold) * full / max(1, next.threshold)
  }

  /// "value / threshold" toward the next tier, nil when complete.
  static func counts(_ item: AchievementProgress) -> (value: Int, threshold: Int)? {
    guard let next = nextTier(item) else { return nil }
    return (min(item.value ?? 0, next.threshold), next.threshold)
  }

  /// The tier pill ("2/3") is shown only for achievements with several tiers.
  static func showsTierPill(_ item: AchievementProgress) -> Bool { (item.tiers ?? []).count > 1 }

  /// The line under the discount bar.
  enum DiscountLine: Equatable {
    case frozen
    case waiting(unlocksAt: Int)
    case maximum(cap: Int)
    case detail(achievements: Int, perAchievement: Int, more: Int, cap: Int)
  }

  static func discountLine(_ discount: AchievementDiscount) -> DiscountLine {
    let percent = discount.percent ?? 0
    let cap = discount.cap ?? 40
    let per = discount.per_achievement ?? 2
    if discount.frozen == true { return .frozen }
    if let unlocks = discount.unlocks_at { return .waiting(unlocksAt: unlocks) }
    if percent >= cap { return .maximum(cap: cap) }
    return .detail(
      achievements: discount.achievements ?? 0, perAchievement: per,
      more: (cap - percent) / max(1, per), cap: cap)
  }
}
