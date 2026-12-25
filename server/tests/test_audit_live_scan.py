"""Synthetic report fixtures exercise the instrument, never the detector."""

import json
import math
import os
import subprocess
import sys
from pathlib import Path

import pytest

from classifier import DEFAULT_CLASS_NAMES
from tools.audit_live_scan import TEMPERATURES, audit, load_plan, plant_nll

SERVER = Path(__file__).resolve().parents[1]


def _plan(tmp_path, rows, *, applied=1.0):
    """One pass per row, from phones that applied this track temperature."""
    passes = []
    for i, (plant, split, label, reply) in enumerate(rows):
        probabilities = dict.fromkeys(DEFAULT_CLASS_NAMES, 0)
        softened = [p ** (1 / applied) for p in (0.95, 0.05)]
        probabilities.update(healthy=softened[0] / sum(softened), pests=softened[1] / sum(softened))
        report = tmp_path / f"report{i}.json"
        report.write_text(json.dumps({
            "completed": True, "inference": True, "input_size": 320, "model_version": "test",
            "elapsed_ms": 1001 + i, "track_temperature": applied,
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
    assert result["phone_server_agreements"] == 1
    assert result["healthy_audit_tracks"] == 5
    assert result["healthy_audit_errors"] == 1
    rate = result["incorrect_red_per_confirmed_plant"]
    assert rate["plants"] == 2
    assert rate["false_red"] == 1
    assert rate["rate"] == 0.5
    assert rate["wilson95"] == pytest.approx([0.09453, 0.90547], abs=1e-5)


def test_a_report_stored_by_the_server_reads_like_a_shared_one(tmp_path):
    plan = _plan(tmp_path, [("p1", "audit", "healthy", "pests")])
    shared = audit(plan)
    report = tmp_path / "report0.json"
    report.write_text(json.dumps({
        "pass_id": "p", "platform": "android", "received_at": "2026-12-25T18:00:00+00:00",
        "report": json.loads(report.read_text()),
    }))
    assert audit(plan) == shared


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
    {"track_temperature": 2.0}, {"track_temperature": None},
])
def test_mixed_models_or_incomplete_scans_are_rejected(tmp_path, changes):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy"), ("p2", "audit", "healthy", "pests")])
    report = tmp_path / "report1.json"
    report.write_text(json.dumps(json.loads(report.read_text()) | changes))
    with pytest.raises(ValueError):
        audit(path)


@pytest.mark.parametrize("value", [0.4, 5.1, "1.0", True, None])
def test_a_track_temperature_no_phone_can_have_is_rejected(tmp_path, value):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy")])
    report = tmp_path / "report0.json"
    report.write_text(json.dumps(json.loads(report.read_text()) | {"track_temperature": value}))
    with pytest.raises(ValueError, match="track temperature"):
        audit(path)


def test_reports_that_do_not_say_what_was_applied_are_rejected(tmp_path):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy")])
    report = tmp_path / "report0.json"
    silent = json.loads(report.read_text())
    del silent["track_temperature"]
    report.write_text(json.dumps(silent))
    with pytest.raises(ValueError, match="missing or mixed"):
        audit(path)


@pytest.mark.parametrize("label,reply", [("unknown", "healthy"), ("healthy", "not_a_plant")])
def test_unknown_labels_and_rejections_are_never_valid_confirmations(tmp_path, label, reply):
    with pytest.raises(ValueError):
        audit(_plan(tmp_path, [("p1", "audit", label, reply)]))


UNJUDGED = {"state": "SCANNING", "views": 0, "probabilities": {}, "audit": False}


def _change(tmp_path, index, changes):
    report = tmp_path / f"report{index}.json"
    payload = json.loads(report.read_text())
    payload["tracks"][0].update(changes)
    report.write_text(json.dumps(payload))


def test_a_leaf_only_the_server_judged_can_still_be_a_false_red(tmp_path):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "pests"), ("p2", "audit", "healthy", "healthy")])
    _change(tmp_path, 0, UNJUDGED)
    result = audit(path)
    assert result["incorrect_red_per_confirmed_plant"]["false_red"] == 1
    assert result["audit_plants"] == result["confirmed_tracks"] == 2
    assert result["phone_judged_confirmed_tracks"] == result["phone_server_agreements"] == 1
    assert result["mean_per_plant_track_nll"] == pytest.approx(0.051293, abs=1e-6)


def test_a_leaf_nobody_judged_needs_no_label(tmp_path):
    path = _plan(tmp_path, [("p1", "audit", "healthy", "healthy")])
    report = tmp_path / "report0.json"
    payload = json.loads(report.read_text())
    payload["tracks"].append(UNJUDGED | {"id": 2, "confirmed_class": None})
    report.write_text(json.dumps(payload))
    assert audit(path)["confirmed_tracks"] == 1
    payload["tracks"][1]["confirmed_class"] = "pests"
    report.write_text(json.dumps(payload))
    with pytest.raises(ValueError, match="human label"):
        audit(path)


def test_one_good_look_that_seemed_healthy_enters_the_healthy_audit(tmp_path):
    path = _plan(tmp_path, [("p1", "audit", "pests", None)])
    _change(tmp_path, 0, {"state": "SEEN", "views": 1})
    result = audit(path)
    assert result["healthy_audit_tracks"] == result["healthy_audit_errors"] == 1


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


def _agreeing(plants, right, split="calibration"):
    """Plants whose phone always says healthy at 95%; ``right`` of them are."""
    return [(f"{split}{i}", split, "healthy" if i < right else "pests", None) for i in range(plants)]


def test_a_given_temperature_is_measured_on_both_splits(tmp_path):
    path = _plan(tmp_path, _agreeing(10, 8) + _agreeing(4, 3, "audit"))
    assert "track_temperature" not in audit(path)
    result = audit(path, track_temperature=2.0)
    measured = result["track_temperature"]
    sure, unsure = (p ** 0.5 for p in (0.95, 0.05))

    def loss(healthy, pests, right):
        return -(right * math.log(healthy) + (1 - right) * math.log(pests)) + math.log(healthy + pests)

    # The floor under the seven absent classes adds up to 7e-6 to the total.
    assert measured == {
        "temperature": 2.0,
        "calibration": {
            "plants": 10, "nll_applied": pytest.approx(loss(0.95, 0.05, 0.8), abs=1e-5),
            "nll": pytest.approx(loss(sure, unsure, 0.8), abs=1e-5),
        },
        "audit": {
            "plants": 4, "nll_applied": pytest.approx(loss(0.95, 0.05, 0.75), abs=1e-5),
            "nll": pytest.approx(loss(sure, unsure, 0.75), abs=1e-5),
        },
    }
    assert measured["audit"]["nll_applied"] == result["mean_per_plant_track_nll"]


def test_the_loss_weighs_plants_not_leaves(tmp_path):
    votes = load_plan(_plan(tmp_path, _agreeing(5, 4))).votes("calibration")
    once = plant_nll(votes, 2.0)
    votes["calibration4"] = votes["calibration4"] * 40
    assert plant_nll(votes, 2.0) == pytest.approx(once)
    assert plant_nll({}, 2.0) is None


def test_the_temperature_the_phones_applied_is_undone_before_another_is_tried(tmp_path):
    rows = _agreeing(10, 8) + _agreeing(4, 3, "audit")
    fresh = audit(_plan(tmp_path, rows), track_temperature=2.0)
    softened = audit(_plan(tmp_path, rows, applied=2.0), track_temperature=1.0)
    assert (fresh["applied_track_temperature"], softened["applied_track_temperature"]) == (1.0, 2.0)
    assert softened["mean_per_plant_track_nll"] == pytest.approx(fresh["track_temperature"]["audit"]["nll"])
    for split in ("calibration", "audit"):
        there, back = fresh["track_temperature"][split], softened["track_temperature"][split]
        assert there["nll"] != pytest.approx(there["nll_applied"], abs=0.01)
        assert back["nll"] == pytest.approx(there["nll_applied"], abs=1e-6)
        assert back["nll_applied"] == pytest.approx(there["nll"], abs=1e-6)


@pytest.mark.parametrize("value", [0.4, 5.1, math.nan])
def test_a_temperature_the_server_refuses_is_not_measured(tmp_path, value):
    with pytest.raises(ValueError, match="between 0.5 and 5.0"):
        audit(_plan(tmp_path, _agreeing(1, 1)), track_temperature=value)


def test_the_command_measures_the_given_temperature(tmp_path):
    path = _plan(tmp_path, _agreeing(3, 2) + _agreeing(2, 1, "audit"))

    def run(*options):
        return subprocess.run(
            [sys.executable, "tools/audit_live_scan.py", str(path), *options],
            cwd=SERVER, capture_output=True, text=True,
        )

    assert json.loads(run("--track-temperature", "1.5").stdout) == audit(path, track_temperature=1.5)
    assert json.loads(run().stdout) == audit(path)
    assert "between 0.5 and 5.0" in run("--track-temperature", "9").stderr


# ── notebook §7b fits what the tool measures ─────────────────────────


def _cell():
    cells = json.loads((SERVER / "train_notebook.ipynb").read_text(encoding="utf-8"))["cells"]
    found = ["".join(cell["source"]) for cell in cells if cell["cell_type"] == "code"]
    return next(source for source in found if "LIVE_TRACK_PLAN = " in source)


@pytest.fixture
def fit(monkeypatch):
    """The cell alone in a fresh kernel, started where Jupyter opens the notebook."""
    monkeypatch.chdir(SERVER)
    namespace: dict = {}
    exec(_cell(), namespace)
    return namespace["fit_live_track_temperature"]


def test_the_notebook_cell_is_skipped_without_a_plan(tmp_path, monkeypatch, capsys):
    monkeypatch.chdir(tmp_path)
    namespace: dict = {}
    exec(_cell(), namespace)
    assert "skipped" in capsys.readouterr().out
    assert "LIVE_TRACK_FIT" not in namespace


def test_the_notebook_cell_runs_its_plan_and_names_the_server_setting(tmp_path, monkeypatch, capsys):
    path = _plan(tmp_path, _agreeing(100, 80) + _agreeing(120, 96, "audit"))
    source = _cell()
    assert source.count("LIVE_TRACK_PLAN = ''") == 1
    # From the repository root too, which is where an editor may start the kernel.
    monkeypatch.chdir(SERVER.parent)
    before = sorted(os.listdir(tmp_path))
    namespace: dict = {}
    exec(source.replace("LIVE_TRACK_PLAN = ''", f"LIVE_TRACK_PLAN = {str(path)!r}"), namespace)
    fitted = namespace["LIVE_TRACK_FIT"]
    # Right 80 times in 100 while saying 95%: 19 ** (1 / T) has to come down to 4.
    assert fitted["temperature"] == round(math.log(19) / math.log(4), 2) == 2.12
    assert fitted["applied"] == 1.0
    # What it prints is what the tool measures.
    measured = audit(path, track_temperature=2.12)["track_temperature"]
    out = capsys.readouterr().out
    for split, plants in (("calibration", 100), ("audit", 120)):
        assert fitted[split] == (measured[split]["nll_applied"], measured[split]["nll"])
        assert fitted[split][1] < fitted[split][0]
        assert f"{split}: {plants} plants, loss {fitted[split][0]:.4f} before, {fitted[split][1]:.4f} after" in out
    assert fitted["audit_change"][1] < 0
    assert "Set LIVE_TRACK_TEMPERATURE to 2.12 on the server: PROD_LIVE_TRACK_TEMPERATURE=2.12" in out
    assert sorted(os.listdir(tmp_path)) == before


def test_no_other_temperature_fits_the_calibration_plants_better(tmp_path, fit):
    path = _plan(tmp_path, _agreeing(50, 43))
    votes = load_plan(path).votes("calibration")
    best = fit(path)["calibration"][1]
    # The fitted value is rounded to two decimals, which costs less than 1e-6 here.
    assert all(plant_nll(votes, 0.5 + step / 20) >= best - 1e-6 for step in range(91))


def test_the_audit_plants_never_move_the_fit(tmp_path, fit):
    rows = _agreeing(60, 48)
    alone = fit(_plan(tmp_path, rows))
    assert "audit" not in alone and alone["advice"].startswith("Keep LIVE_TRACK_TEMPERATURE at 1: there are no audit")
    # Held-out plants on which the phone is right to be sure: the same value, and no advice to use it.
    judged = fit(_plan(tmp_path, rows + _agreeing(50, 50, "audit")))
    assert judged["temperature"] == alone["temperature"]
    assert judged["audit"][1] > judged["audit"][0]
    assert judged["advice"].startswith("Keep LIVE_TRACK_TEMPERATURE at 1: the loss of the audit plants does not fall")


def test_a_gain_the_audit_plants_do_not_prove_is_not_advised(tmp_path, fit):
    result = fit(_plan(tmp_path, _agreeing(60, 48) + _agreeing(50, 44, "audit")))
    assert result["audit"][1] < result["audit"][0]
    assert result["audit_change"][0] < 0 < result["audit_change"][1]
    assert result["advice"].startswith("Keep LIVE_TRACK_TEMPERATURE at 1: the audit loss falls, but not clearly")


@pytest.mark.parametrize("plants,right", [(1, 0), (49, 30), (50, 30)])
def test_fewer_than_50_audit_plants_keep_the_applied_value(tmp_path, fit, plants, right):
    """One plant alone has an interval without width, which would prove any gain."""
    result = fit(_plan(tmp_path, _agreeing(60, 48) + _agreeing(plants, right, "audit")))
    assert result["audit_change"][1] < 0
    keep = f"Keep LIVE_TRACK_TEMPERATURE at 1: there are too few audit plants to judge the new value on, {plants} of"
    assert result["advice"].startswith(keep if plants < 50 else "Set LIVE_TRACK_TEMPERATURE to 2.12 on the server")


def test_the_fit_stays_in_the_range_the_server_accepts(tmp_path, fit):
    assert TEMPERATURES == (0.5, 5.0)
    for right, limit in ((60, 0.5), (0, 5.0)):
        result = fit(_plan(tmp_path, _agreeing(60, right) + _agreeing(60, right, "audit")))
        assert result["temperature"] == limit
        assert "limit of the allowed range" in result["advice"]


def test_a_small_calibration_split_is_refused_unless_it_is_a_trial(tmp_path, fit):
    path = _plan(tmp_path, _agreeing(49, 39) + _agreeing(120, 96, "audit"))
    with pytest.raises(RuntimeError, match="49 calibration plants are too few"):
        fit(path)
    trial = fit(path, allow_small=True)
    assert trial["temperature"] > 1.5 and trial["audit_change"][1] < 0
    assert "trial run" in trial["advice"]
    with pytest.raises(RuntimeError, match="0 calibration plants"):
        fit(_plan(tmp_path, _agreeing(60, 48, "audit")), allow_small=True)


def test_a_second_fit_starts_from_what_the_phones_had_applied(tmp_path, fit):
    """Passes recorded after the setting changed lead to the same value, not back to 1."""
    rows = _agreeing(100, 80) + _agreeing(60, 48, "audit")
    first = fit(_plan(tmp_path, rows))
    second = fit(_plan(tmp_path, rows, applied=first["temperature"]))
    assert second["applied"] == second["temperature"] == first["temperature"]
    for split in ("calibration", "audit"):
        assert second[split] == pytest.approx((first[split][1], first[split][1]), abs=1e-6)
    assert "Keep LIVE_TRACK_TEMPERATURE at 2.12" in second["advice"]
