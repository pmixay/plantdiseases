"""Audit human-labelled, image-free live reports. Run offline, see docs/LIVE_SCAN_AUDIT.md."""

import argparse
import json
import math
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from classifier import DEFAULT_CLASS_NAMES  # noqa: E402

CLASSES = set(DEFAULT_CLASS_NAMES)


def _plant_rate(flags: dict[str, bool]) -> dict:
    """A two-sided 95% Wilson score interval. A small clean sample still has uncertainty."""
    n = len(flags)
    hits = sum(flags.values())
    if not n:
        return {"plants": 0, "false_red": 0, "rate": None, "wilson95": None}
    p = hits / n
    z = 1.959963984540054
    scale = 1 + z**2 / n
    center = (p + z**2 / (2 * n)) / scale
    radius = z * math.sqrt((p * (1 - p) + z**2 / (4 * n)) / n) / scale
    return {
        "plants": n, "false_red": hits, "rate": p,
        "wilson95": [max(0.0, center - radius), min(1.0, center + radius)],
    }


def _labelled_tracks(report: dict, labels: dict):
    """Require independent labels for every judged track, including unconfirmed ones."""
    if not isinstance(report["tracks"], list) or not isinstance(labels, dict):
        raise ValueError("invalid track or label list")
    seen = set()
    for track in report["tracks"]:
        key = str(track["id"])
        probs = track["probabilities"]
        if key in seen or type(track["id"]) is not int or track["id"] < 1:
            raise ValueError("invalid or duplicate track")
        seen.add(key)
        confirmed = track["confirmed_class"]
        if not isinstance(probs, dict) or type(track["views"]) is not int or type(track["audit"]) is not bool:
            raise ValueError("invalid track evidence")
        if track["state"] == "SCANNING":
            if not probs and track["views"] == 0 and confirmed is None and not track["audit"]:
                continue
            raise ValueError("unexpected evidence for a scanning track")
        if track["state"] not in {"HEALTHY", "SEEN", "UNSURE"}:
            raise ValueError("expected the local state before confirmation")
        if key not in labels or labels[key] not in CLASSES:
            raise ValueError("missing or invalid human label")
        if not 1 <= track["views"] <= 4 or set(probs) != CLASSES:
            raise ValueError("invalid vote or class set")
        if any(type(p) not in (int, float) or not 0 <= p <= 1 for p in probs.values()):
            raise ValueError("invalid probabilities")
        if abs(sum(probs.values()) - 1) > 0.0001:
            raise ValueError("probabilities must sum to one")
        if confirmed is not None and confirmed not in CLASSES - {"not_a_plant"}:
            raise ValueError("invalid confirmation")
        if track["audit"] and track["state"] != "HEALTHY":
            raise ValueError("invalid healthy audit")
        yield track, labels[key]
    if set(labels) - seen:
        raise ValueError("label for an absent track")


def audit(path: Path) -> dict:
    plans = json.loads(path.read_text())
    if not isinstance(plans, list) or not plans:
        raise ValueError("expected a non-empty list of passes")
    splits: dict[str, str] = {}
    seen = set()
    flags: dict[str, bool] = {}
    nll: dict[str, list[float]] = {}
    calibration = audit_scans = confirmed = agreements = audits = misses = 0
    instrument = None
    for row in plans:
        plant, split = row["plant"], row["split"]
        if not isinstance(plant, str) or not plant.strip() or split not in {"audit", "calibration"}:
            raise ValueError("invalid plant key or split")
        if splits.setdefault(plant, split) != split:
            raise ValueError("a plant crosses calibration and audit")
        report = json.loads((path.parent / row["report"]).read_text())
        key = json.dumps(report, sort_keys=True)
        if key in seen:
            raise ValueError("duplicate report")
        seen.add(key)
        if report["completed"] is not True or report["inference"] is not True:
            raise ValueError("only completed inference passes are eligible")
        config = report["model_version"], report["input_size"]
        if (not isinstance(config[0], str) or not config[0].strip()
                or config[1] not in (320, 640) or config != (instrument or config)):
            raise ValueError("missing or mixed model version or detector resolution")
        instrument = config
        tracks = list(_labelled_tracks(report, row["labels"]))
        if not tracks:
            raise ValueError("no judged tracks in report")
        if split == "calibration":
            calibration += 1
            continue
        audit_scans += 1
        for track, truth in tracks:
            probs = track["probabilities"]
            nll.setdefault(plant, []).append(-math.log(max(1e-12, probs[truth])))
            if track["audit"]:
                audits += 1
                misses += truth != "healthy"
            answer = track["confirmed_class"]
            if answer is None:
                continue
            confirmed += 1
            agreements += max(probs, key=probs.get) == answer
            wrong_red = answer != "healthy" and answer != truth
            flags[plant] = flags.get(plant, False) or wrong_red
    return {
        "model_version": instrument[0], "input_size": instrument[1],
        "calibration_passes": calibration,
        "calibration_plants": sum(split == "calibration" for split in splits.values()),
        "audit_passes": audit_scans,
        "audit_plants": len(nll),
        "mean_per_plant_track_nll": statistics.fmean(map(statistics.fmean, nll.values())) if nll else None,
        "phone_gamma_agreements": agreements, "confirmed_tracks": confirmed,
        "healthy_audit_tracks": audits, "healthy_audit_errors": misses,
        "incorrect_red_per_confirmed_plant": _plant_rate(flags),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plan", type=Path)
    try:
        print(json.dumps(audit(parser.parse_args().plan), indent=2))
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))
