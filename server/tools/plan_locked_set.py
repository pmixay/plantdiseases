"""Plan a private locked split from an export and a separate review ledger.

Writes decisions only. Never copy the ledger into a supplement or infer a
review from a prediction. See docs/DATASET_LABELING_PLAN.md for the schema.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from collections import defaultdict
from pathlib import Path

from .build_ood_benchmark import load_class_names


def plan(samples: list[dict], reviews: dict, permille: int = 500) -> list[dict]:
    if not 0 <= permille <= 1000:
        raise ValueError("invalid permille")
    classes = set(load_class_names())
    groups: dict[str, list[dict]] = defaultdict(list)
    ids: set[str] = set()
    for sample in samples:
        sid, family = sample["sample_id"], sample["capture_family"]
        if not sid or not family or sid in ids:
            raise ValueError("missing family or invalid sample id")
        ids.add(sid)
        groups[family].append(sample)
    if reviews.keys() - ids:
        raise ValueError("review outside this export")
    decisions = []
    for family, rows in sorted(groups.items()):
        labels = set()
        eligible = True
        for row in rows:
            review = reviews.get(row["sample_id"], {})
            label = review.get("label")
            labels.add(label)
            feedback = row["hints"].get("user_feedback")
            eligible &= bool(
                row["origin"] == "training_store"
                and row["training_store"]["source"] == "consented_scan"
                and row["offline_usage"] == "evaluation_eligible"
                and row["hints"]["model"].get("version")
                and feedback and not feedback.get("out_of_head")
                and (feedback.get("correct") is True or feedback.get("corrected_class") in classes)
                and review.get("sha256") == row["sha256"]
                and review.get("agreement") == "agreed"
                and review.get("first_seen_model_version") == "never"
                and label in classes
            )
        # One unresolved or previously used sibling quarantines the family.
        split = "review"
        if eligible and len(labels) == 1:
            digest = hashlib.sha1(f"locked|{family}".encode(), usedforsecurity=False)
            split = "locked" if int(digest.hexdigest(), 16) % 1000 < permille else "train_only"
        for row in sorted(rows, key=lambda r: r["sample_id"]):
            decisions.append({
                "sample_id": row["sample_id"], "capture_family_id": family,
                "split": split, "label": next(iter(labels)) if split != "review" else None,
                "recorded_under_model_version": (row["hints"].get("model") or {}).get("version"),
            })
    return decisions


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("reviews", type=Path)
    parser.add_argument("--permille", type=int, default=500)
    args = parser.parse_args()
    samples = [json.loads(line) for line in args.manifest.read_text().splitlines()]
    for decision in plan(samples, json.loads(args.reviews.read_text()), args.permille):
        print(json.dumps(decision, sort_keys=True))


if __name__ == "__main__":
    main()
