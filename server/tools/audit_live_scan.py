"""Audit human-labelled, image-free live reports. Run offline, see docs/LIVE_SCAN_AUDIT.md.

This measures. The track temperature itself is fitted in server/train_notebook.ipynb (§7b),
which reads its passes through ``load_plan`` and scores them with ``plant_nll``.
"""

import argparse
import json
import math
import statistics
import sys
from pathlib import Path
from typing import NamedTuple

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from classifier import DEFAULT_CLASS_NAMES  # noqa: E402

CLASSES = set(DEFAULT_CLASS_NAMES)
# The range the server accepts for LIVE_TRACK_TEMPERATURE.
TEMPERATURES = (0.5, 5.0)

# The fused phone vector, before any temperature, and the human label of each
# judged track, by plant.
Votes = dict[str, list[tuple[dict[str, float], str]]]


class Pass(NamedTuple):
    plant: str
    split: str
    # Every track the phone or the server judged, with its human label.
    tracks: list[tuple[dict, str]]


class Plan(NamedTuple):
    """Validated passes that share one instrument."""

    model_version: str
    input_size: int
    # What the phones had already applied to the vectors in their reports.
    track_temperature: float
    passes: list[Pass]

    def votes(self, split: str) -> Votes:
        votes: Votes = {}
        for row in self.passes:
            for track, truth in row.tracks:
                if row.split == split and track["probabilities"]:
                    vote = _unsoftened(track["probabilities"], self.track_temperature), truth
                    votes.setdefault(row.plant, []).append(vote)
        return votes


def _is_temperature(value: object) -> bool:
    return type(value) in (int, float) and TEMPERATURES[0] <= value <= TEMPERATURES[1]


def _unsoftened(probs: dict[str, float], temperature: float) -> dict[str, float]:
    """The phone's fused vector before it applied ``temperature``."""
    if temperature == 1:
        return probs
    raw = {name: p ** temperature for name, p in probs.items()}
    total = sum(raw.values())
    return {name: p / total for name, p in raw.items()}


def plant_nll(votes: Votes, temperature: float = 1.0) -> float | None:
    """Negative log likelihood after the phone's ``p ** (1 / T)``, renormalised.

    Averaged within each plant first, so a plant with many leaves or passes
    weighs as much as any other.
    """
    if not votes:
        return None

    def loss(probs: dict[str, float], truth: str) -> float:
        scaled = {name: math.log(max(1e-12, p)) / temperature for name, p in probs.items()}
        top = max(scaled.values())
        return top - scaled[truth] + math.log(sum(math.exp(s - top) for s in scaled.values()))

    return statistics.fmean(
        statistics.fmean(loss(probs, truth) for probs, truth in tracks) for tracks in votes.values()
    )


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
    """Require independent labels for every track the phone or the server judged."""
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
        # The phone had no opinion on this leaf. The server can still have confirmed its photo.
        unjudged = track["state"] == "SCANNING"
        if unjudged and (probs or track["views"] != 0 or track["audit"]):
            raise ValueError("unexpected evidence for a scanning track")
        if unjudged and confirmed is None:
            continue
        if track["state"] not in {"SCANNING", "HEALTHY", "SEEN", "UNSURE"}:
            raise ValueError("expected the local state before confirmation")
        if key not in labels or labels[key] not in CLASSES:
            raise ValueError("missing or invalid human label")
        if not unjudged:
            if not 1 <= track["views"] <= 4 or set(probs) != CLASSES:
                raise ValueError("invalid vote or class set")
            if any(type(p) not in (int, float) or not 0 <= p <= 1 for p in probs.values()):
                raise ValueError("invalid probabilities")
            if abs(sum(probs.values()) - 1) > 0.0001:
                raise ValueError("probabilities must sum to one")
        if confirmed is not None and confirmed not in CLASSES - {"not_a_plant"}:
            raise ValueError("invalid confirmation")
        if track["audit"] and track["state"] not in {"HEALTHY", "SEEN"}:
            raise ValueError("invalid healthy audit")
        yield track, labels[key]
    if set(labels) - seen:
        raise ValueError("label for an absent track")


def load_plan(path: Path) -> Plan:
    rows = json.loads(path.read_text())
    if not isinstance(rows, list) or not rows:
        raise ValueError("expected a non-empty list of passes")
    splits: dict[str, str] = {}
    seen = set()
    passes = []
    instrument = None
    for row in rows:
        plant, split = row["plant"], row["split"]
        if not isinstance(plant, str) or not plant.strip() or split not in {"audit", "calibration"}:
            raise ValueError("invalid plant key or split")
        if splits.setdefault(plant, split) != split:
            raise ValueError("a plant crosses calibration and audit")
        report = json.loads((path.parent / row["report"]).read_text())
        # The server stores a report it was sent in an envelope with the pass id.
        report = report.get("report", report)
        key = json.dumps(report, sort_keys=True)
        if key in seen:
            raise ValueError("duplicate report")
        seen.add(key)
        if report["completed"] is not True or report["inference"] is not True:
            raise ValueError("only completed inference passes are eligible")
        config = report["model_version"], report["input_size"], report.get("track_temperature")
        if (not isinstance(config[0], str) or not config[0].strip() or config[1] not in (320, 640)
                or not _is_temperature(config[2]) or config != (instrument or config)):
            raise ValueError("missing or mixed model version, detector resolution or track temperature")
        instrument = config
        tracks = list(_labelled_tracks(report, row["labels"]))
        if not tracks:
            raise ValueError("no judged tracks in report")
        passes.append(Pass(plant, split, tracks))
    return Plan(*instrument, passes)


def _track_loss(plan: Plan, temperature: float) -> dict:
    """The loss with a given temperature beside the loss with the one the phones applied."""
    if not _is_temperature(temperature):
        raise ValueError(f"the track temperature must be between {TEMPERATURES[0]} and {TEMPERATURES[1]}")
    result: dict = {"temperature": temperature}
    for split in ("calibration", "audit"):
        votes = plan.votes(split)
        result[split] = {
            "plants": len(votes),
            "nll_applied": plant_nll(votes, plan.track_temperature),
            "nll": plant_nll(votes, temperature),
        }
    return result


def audit(path: Path, *, track_temperature: float | None = None) -> dict:
    plan = load_plan(path)
    held_out = [row for row in plan.passes if row.split == "audit"]
    flags: dict[str, bool] = {}
    confirmed = compared = agreements = audits = misses = 0
    for row in held_out:
        for track, truth in row.tracks:
            probs = track["probabilities"]
            if track["audit"]:
                audits += 1
                misses += truth != "healthy"
            answer = track["confirmed_class"]
            if answer is None:
                continue
            confirmed += 1
            if probs:
                compared += 1
                agreements += max(probs, key=probs.get) == answer
            wrong_red = answer != "healthy" and answer != truth
            flags[row.plant] = flags.get(row.plant, False) or wrong_red
    votes = plan.votes("audit")
    result = {
        "model_version": plan.model_version, "input_size": plan.input_size,
        "applied_track_temperature": plan.track_temperature,
        "calibration_passes": len(plan.passes) - len(held_out),
        "calibration_plants": len(plan.votes("calibration")),
        "audit_passes": len(held_out),
        "audit_plants": len({row.plant for row in held_out}),
        "mean_per_plant_track_nll": plant_nll(votes, plan.track_temperature),
        "confirmed_tracks": confirmed,
        "phone_server_agreements": agreements, "phone_judged_confirmed_tracks": compared,
        "healthy_audit_tracks": audits, "healthy_audit_errors": misses,
        "incorrect_red_per_confirmed_plant": _plant_rate(flags),
    }
    if track_temperature is not None:
        result["track_temperature"] = _track_loss(plan, track_temperature)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plan", type=Path)
    parser.add_argument(
        "--track-temperature", type=float, metavar="VALUE",
        help="also measure the loss with this LIVE_TRACK_TEMPERATURE on both splits; "
             "server/train_notebook.ipynb §7b fits one",
    )
    args = parser.parse_args()
    try:
        print(json.dumps(audit(args.plan, track_temperature=args.track_temperature), indent=2))
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))
