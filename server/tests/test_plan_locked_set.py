"""Generated records exercise the split logic only. Never publish these as T."""

import hashlib

import pytest

from tools.plan_locked_set import plan


def test_synthetic_export_is_stable_and_keeps_families_together():
    rows = []
    reviews = {}
    for i in range(80):
        sid = f"synthetic-{i}"
        digest = hashlib.sha256(sid.encode()).hexdigest()
        rows.append({
            "sample_id": sid, "sha256": digest, "capture_family": f"pair-{i // 2}",
            "origin": "training_store", "training_store": {"source": "consented_scan"},
            "hints": {"model": {"version": "test"}, "user_feedback": {"correct": True}},
            "offline_usage": "evaluation_eligible",
        })
        reviews[sid] = {
            "sha256": digest, "label": "healthy", "agreement": "agreed",
            "first_seen_model_version": "never",
        }
    result = plan(rows, reviews)
    assert result == plan(rows[::-1], reviews)
    assert {r["split"] for r in result} == {"locked", "train_only"}
    assert all(a["split"] == b["split"] for a, b in zip(result[::2], result[1::2], strict=True))
    reviews["synthetic-0"]["first_seen_model_version"] = "2.7.5"
    reviews["synthetic-2"]["label"] = "pests"
    rows[4]["offline_usage"] = "train_only"
    del reviews["synthetic-6"]
    rows[8]["origin"] = "forum"
    rows[10]["hints"]["user_feedback"]["out_of_head"] = True
    reviews["synthetic-12"]["sha256"] = "wrong"
    assert sum(r["split"] == "review" for r in plan(rows, reviews)) == 14
    with pytest.raises(ValueError):
        plan(rows + rows[:1], reviews)
