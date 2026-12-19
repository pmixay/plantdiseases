"""Synthetic report fixtures exercise the instrument, never the detector."""

import json

import pytest

from classifier import DEFAULT_CLASS_NAMES
from tools.audit_live_scan import audit


def _plan(tmp_path, rows):
    passes = []
    for i, (plant, split, label, reply) in enumerate(rows):
        probabilities = dict.fromkeys(DEFAULT_CLASS_NAMES, 0)
        probabilities.update(healthy=0.95, pests=0.05)
        report = tmp_path / f"report{i}.json"
        report.write_text(json.dumps({
            "completed": True, "inference": True, "input_size": 320, "model_version": "test",
            "elapsed_ms": 1001 + i,
            "tracks": [{
                "id": 1, "views": 2, "probabilities": probabilities, "state": "HEALTHY",
                "confirmed_class": reply, "audit": True,
            }],
        }))
        passes.append({"plant": plant, "split": split, "labels": {"1": label}, "report": report.name})
    path = tmp_path / "plan.json"
    path.write_text(json.dumps(passes))
    return path


def test_false_red_is_per_plant_and_calibration_cannot_enter_the_audit(tmp_path):
    result = audit(_plan(tmp_path, [
        ("p1", "audit", "healthy", "healthy"),
        ("p1", "audit", "healthy", "pests"),
        ("p1", "audit", "healthy", "pests"),
        ("p2", "audit", "pests", "pests"),
        ("p3", "audit", "healthy", None),
        ("p4", "calibration", "healthy", "pests"),
    ]))
    assert result["calibration_passes"] == 1
    assert result["audit_passes"] == 5
    assert result["audit_plants"] == 3
    assert result["confirmed_tracks"] == 4
    assert result["phone_gamma_agreements"] == 1
    assert result["healthy_audit_tracks"] == 5
    assert result["healthy_audit_errors"] == 1
    rate = result["incorrect_red_per_confirmed_plant"]
    assert rate["plants"] == 2
    assert rate["false_red"] == 1
    assert rate["rate"] == 0.5
    assert rate["wilson95"] == pytest.approx([0.09453, 0.90547], abs=1e-5)


def test_no_confirmations_is_not_a_zero_error_rate(tmp_path):
    result = audit(_plan(tmp_path, [("p1", "audit", "healthy", None)]))
    assert result["incorrect_red_per_confirmed_plant"]["rate"] is None
    assert result["mean_per_plant_track_nll"] == pytest.approx(0.051293, abs=1e-6)


def test_splits_are_disjoint_by_plant(tmp_path):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy"), ("p1", "calibration", "healthy", "pests")])
    with pytest.raises(ValueError, match="crosses"):
        audit(path)


def test_repeated_report_cannot_pad_the_sample(tmp_path):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy"), ("p2", "audit", "healthy", "pests")])
    (tmp_path / "report1.json").write_text((tmp_path / "report0.json").read_text())
    with pytest.raises(ValueError, match="duplicate report"):
        audit(path)


@pytest.mark.parametrize("changes", [
    {"model_version": "other"}, {"completed": False}, {"inference": False}, {"input_size": 640},
])
def test_mixed_models_or_incomplete_scans_are_rejected(tmp_path, changes):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy"), ("p2", "audit", "healthy", "pests")])
    report = tmp_path / "report1.json"
    report.write_text(json.dumps(json.loads(report.read_text()) | changes))
    with pytest.raises(ValueError):
        audit(path)


@pytest.mark.parametrize("label,reply", [("unknown", "healthy"), ("healthy", "not_a_plant")])
def test_unknown_labels_and_rejections_are_never_valid_confirmations(tmp_path, label, reply):
    with pytest.raises(ValueError):
        audit(_plan(tmp_path, [("p1", "audit", label, reply)]))


@pytest.mark.parametrize("changes", [
    {"state": "DISEASED"}, {"state": "SCANNING"}, {"state": "UNSURE", "audit": True},
    {"views": True}, {"probabilities": {"healthy": 1.0}}, {"probabilities": None},
])
def test_corrupt_or_overwritten_phone_votes_cannot_enter_the_audit(tmp_path, changes):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "pests")])
    report = tmp_path / "report0.json"
    payload = json.loads(report.read_text())
    payload["tracks"][0].update(changes)
    report.write_text(json.dumps(payload))
    with pytest.raises(ValueError):
        audit(path)
