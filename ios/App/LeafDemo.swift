#if DEBUG
import UIKit

/// Only reachable with both -UITest and -LiveAdmin. Reuse public guide artwork.
enum LeafDemo {
  static func display() -> LeafDisplay? {
    guard let healthy = UIImage(named: "healthy.jpg")?.jpegData(compressionQuality: 0.75),
      let spot = UIImage(named: "leaf_spot.jpg")?.jpegData(compressionQuality: 0.75) else { return nil }
    let box = LiveBox(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9, score: 1)
    let photos = [LeafPhoto(id: 1, time: 0, target: box, jpeg: spot),
                  LeafPhoto(id: 2, time: 1, target: box, jpeg: healthy)]
    let submission = LeafSubmission(photos: photos, overview: healthy, outlines: [], metrics: LeafMetrics())
    let snapshot = LeafSnapshot(advice: LeafAdvice(hint: .more), goal: 3, photos: photos)
    return LeafDisplay(snapshot: snapshot, time: 1, scene: LeafScene(), marks: [], submission: submission)
  }

  static func record(_ batch: LeafSubmission) throws -> LeafRecord {
    let answers = ["leaf_spot", "healthy"].map { key -> Diagnosis in
      var d = Diagnosis(class_name: key, disease_name: names[key]?[0], disease_name_ru: names[key]?[1],
                        confidence: 1, verdict_status: "accepted", family: "gamma", is_healthy: key == "healthy")
      d.all_probs = Dictionary(uniqueKeysWithValues: Diagnosis.labels.map { ($0, Float($0 == key ? 1 : 0)) })
      d.top_k = [Diagnosis.Candidate(class: key, confidence: 1)]
      d.requested_family = "gamma"
      d.detection = Diagnosis.Detection(is_diseased: key != "healthy", image_width: 800, image_height: 600, regions: [])
      return d
    }
    return LeafRecord(id: batch.id, date: Date(), photos: batch.photos, overview: batch.overview,
                      outlines: [], results: answers, metrics: batch.metrics, plant: batch.plant)
  }
}
#endif
