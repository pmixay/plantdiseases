"""Family-held-out vote comparison on crop_gap/v1 recordings (NumPy only).

Run from server: python -m tools.vote_cv rows275.json --manifest ... --analysis ...
The first candidate is the incumbent. Every bootstrap draw repeats selection
on the other four folds. All five seeds share family multiplicities.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
from collections import Counter
from pathlib import Path

import numpy as np

from .crop_gap import Boot, Rows

SEEDS = (11, 23, 37, 53, 71)
DISEASES = ("gray_mold_botrytis", "leaf_scorch_underwatering", "leaf_spot",
            "nutrient_deficiency", "powdery_mildew")


def folds(groups, seed):
    families, inverse = np.unique(groups, return_inverse=True)
    if len(families) < 5:
        raise ValueError("need at least five families")
    return (np.random.default_rng(seed).permutation(len(families)) % 5)[inverse]


def candidates(rows):
    if not rows.has_whole_member.all():
        raise ValueError("need a recorded frame member in every row")
    frame = rows.whole_member
    sums = np.array([c["p"].sum(axis=0) for c in rows.crops])
    n = rows.n_crops[:, None]
    votes = {f"w={w}": (sums + w * frame) / (n + w) for w in (1, 2, 3, 4, 6, 8)}
    votes["frame"] = frame
    votes["area"] = np.array([(c["area"] @ c["p"] + f) / (1 + c["area"].sum())
                              for c, f in zip(rows.crops, frame, strict=True)])
    unanimous = np.array([len(c["p"]) >= 2 and len(set(c["p"].argmax(1))) == 1
                          for c in rows.crops])
    mean = votes["w=1"]
    margin = mean.max(1) - mean[np.arange(len(frame)), frame.argmax(1)]
    for gap in (0, 0.1, 0.25):
        switch = unanimous & (margin > gap)
        votes[f"agree>{gap}"] = np.where(switch[:, None], mean, frame)
    return votes, unanimous


def slices(rows, manifest, analysis):
    """Separate probable validation/calibration use from the v8 hash carve and v9 additions."""
    def read(path):
        with path.open(newline="") as src:
            return {r["filename"]: r for r in csv.DictReader(src)}

    old = read(analysis / "supplement_manifest_next.csv")
    v9 = read(manifest)
    hold = set()
    for name, row in old.items():
        key = re.sub(r"[^A-Za-z0-9_.-]", "_", f"supp_{row['class']}_{Path(name).stem}")
        bucket = int.from_bytes(hashlib.sha1(f"supplement|{key}".encode()).digest()[:4], "big") % 1000
        if row["split_hint"] == "eval_ok" and bucket < 300:
            hold.add(name)
    card = json.loads((analysis / "model_card.json").read_text())
    if Counter(old[k]["class"] for k in hold) != Counter(card["holdout_counts"]):
        raise ValueError("v8 holdout reconstruction does not match model card")
    items = [r["item"] for r in rows.rows]
    for r, k in zip(rows.rows, items, strict=True):
        m = v9[k]
        if (m["capture_family_id"] != r["group"] or m["class"] != r["y"]
                or m["split_hint"] != "eval_ok" or m["first_seen_model_version"] != "never"
                or m["filter_verdict"] != "keep"):
            raise ValueError(f"v9 manifest mismatch: {k}")
        if k in old and (old[k]["first_seen_model_version"] or old[k]["phash"] != m["phash"]
                         or old[k]["class"] != m["class"]):
            raise ValueError(f"v8 stamp or identity mismatch: {k}")
    legacy = np.array([k in old for k in items])
    carved = np.array([k in hold for k in items])
    origins = {"v8 holdout": carved, "v8 other": legacy & ~carved, "new v9": ~legacy}
    parts = origins.copy()
    for key in ("provenance", "stratum"):
        values = np.array([v9[k][key] for k in items])
        for value in np.unique(values):
            if value and value != "new_v9":
                parts[value] = values == value
    parts["new v9 other"] = ~legacy & np.array([not v9[k]["stratum"] for k in items])
    for name, mask in origins.items():
        for label in ("healthy", DISEASES[1], DISEASES[3]):
            sub = mask & (rows.y == rows.names.index(label))
            if sub.any():
                parts[f"{name} {label}"] = sub
    return parts


def counts(rows, votes, parts):
    """Row x candidate x sufficient statistics for pooled out-of-fold metrics."""
    p = np.stack(list(votes.values()), axis=1)
    pred, y = p.argmax(2), rows.y[:, None]
    h, nap = map(rows.names.index, ("healthy", "not_a_plant"))
    fire = (y == h) & (pred != h) & (pred != nap)
    cols = {"correct": pred == y, "fire": fire, "strong": fire & (p.max(2) >= 0.65)}
    for label in rows.names:
        k = rows.names.index(label)
        cols["tp " + label] = (pred == k) & (y == k)
        cols["calls " + label] = pred == k
        if label in (DISEASES[1], DISEASES[3]):
            cols["miss " + label] = (y == k) & (pred == h)
    for name, mask in parts.items():
        cols[name] = (pred == y) & mask[:, None]
    return np.stack(list(cols.values()), axis=2).astype(float), list(cols)


def metrics(totals, keys, support, parts):
    """totals has axes draw, candidate, statistic. support is per draw."""
    c = dict(zip(keys, totals.transpose(2, 0, 1), strict=True))
    with np.errstate(divide="ignore", invalid="ignore"):
        out = {"accuracy": c["correct"] / support["all"]}
        for key in ("fire", "strong"):
            out[key] = c[key] / support["healthy"]
        for label in (DISEASES[1], DISEASES[3]):
            out["to healthy " + label] = c["miss " + label] / support[label]
        f1 = {}
        for label in support["names"]:
            tp, called, actual = c["tp " + label], c["calls " + label], support[label]
            out["R " + label] = tp / actual
            out["P " + label] = tp / called
            f1[label] = 2 * tp / (actual + called)
        # Give each class drawn at least once the same weight, including healthy and NAP.
        present = [support[label] > 0 for label in f1]
        out["macro_f1"] = sum(np.where(mask, f, 0) for mask, f in
                              zip(present, f1.values(), strict=True)) / sum(present)
        for group, labels in (("disease5", DISEASES), ("disease6", (*DISEASES, "pests")),
                              ("supported7", (*DISEASES, "healthy", "not_a_plant"))):
            out[group] = np.mean([f1[label] for label in labels], axis=0)
        for name in parts:
            out[name] = c[name] / support[name]
    return out


def choose(score, eligible):
    """Healthy safeguards against the incumbent, then accuracy, F1 and grid order."""
    ok = np.broadcast_to(eligible, score["accuracy"].shape).copy()
    for key, sign in (("R healthy", 1), ("P healthy", 1), ("fire", -1), ("strong", -1)):
        value = score[key] * sign
        ok &= value >= value[:, :1]
    ok[:, 0] = True
    for key in ("accuracy", "disease5"):
        value = np.where(ok, np.nan_to_num(score[key], nan=-1), -np.inf)
        ok &= value == value.max(axis=1, keepdims=True)
    return ok.argmax(1)


def cross_validate(rows, votes, parts, boot, *, joint_only=False):
    data, keys = counts(rows, votes, parts)
    weights = np.vstack([np.ones(rows.n), boot.W])
    masks = {"all": np.ones(rows.n, bool), **{k: rows.y == i for i, k in enumerate(rows.names)}, **parts}
    design = np.column_stack([data.reshape(rows.n, -1), *masks.values()])

    def unpack(x):
        totals = x[:, :-len(masks)].reshape(len(x), len(votes), -1)
        support = {k: x[:, i:i+1] for i, k in enumerate(masks, start=x.shape[1] - len(masks))}
        support["names"] = rows.names
        return totals, support

    full = weights @ design
    totals, support = unpack(full)
    fixed = metrics(totals, keys, support, parts)
    names = list(votes)
    strategies = {"joint": np.ones(len(names), bool),
                  "weights": np.array([k.startswith("w=") for k in names]),
                  "area": np.array([k == "area" for k in names]),
                  "agree": np.array([k.startswith("agree") for k in names])}
    if joint_only:
        strategies = {"joint": strategies["joint"]}
    pooled = {k: np.zeros_like(totals[:, :1]) for k in strategies}
    picks = {k: [] for k in strategies}
    seed_acc = []
    for seed in SEEDS:
        split = folds(rows.groups, seed)
        correct = 0
        for fold in range(5):
            test = split == fold
            held = weights[:, test] @ design[test]
            train, den = unpack(full - held)
            score = metrics(train, keys, den, parts)
            held_counts, _ = unpack(held)
            for k, eligible in strategies.items():
                index = choose(score, eligible)
                picks[k].append(names[index[0]])
                selected = held_counts[np.arange(len(weights)), index]
                pooled[k][:, 0] += selected
                if k == "joint":
                    correct += selected[0, keys.index("correct")]
        seed_acc.append(correct / rows.n)
    cv = {k: metrics(v / len(SEEDS), keys, support, parts) for k, v in pooled.items()}
    return fixed, cv, picks, seed_acc


def fmt(x, signed=False):
    valid = x[1:][np.isfinite(x[1:])]
    if not len(valid) or not np.isfinite(x[0]):
        return "—"
    lo, hi = np.percentile(valid, [2.5, 97.5])
    spec = "+.2f" if signed else ".2f"
    return f"{100*x[0]:{spec}} [{100*lo:{spec}}, {100*hi:{spec}}]"


def describe(rows, votes, unanimous, boot):
    p = rows.whole_member
    n = rows.n_crops
    area = np.array([max(c["area"], default=0) for c in rows.crops])
    conf = np.array([max(c["conf"], default=0) for c in rows.crops])
    entropy = -(p * np.log(p.clip(1e-30))).sum(1)
    diff = (votes["w=1"].argmax(1) == rows.y).astype(float) - (p.argmax(1) == rows.y)
    masks = {f"crops {i}": n == i for i in range(5)}
    for key, val, cuts in (("max area", area, (0.1, 0.4)), ("best det", conf, (0.4, 0.8)),
                           ("frame max", p.max(1), (0.5, 0.9)), ("entropy", entropy, (0.3, 1))):
        bins = np.digitize(val, cuts)
        for i in range(3):
            masks[f"{key} {i}"] = (bins == i) & (n > 0)
    masks["split"] = (n >= 2) & ~unanimous
    masks["unanimous"] = unanimous
    for key, mask in masks.items():
        point, lo, hi = boot.rate(diff, mask)
        print(f"| {key} | {mask.sum()} | {sum(diff[mask]>0)} | {sum(diff[mask]<0)} "
              f"| {100*point:+.2f} [{100*lo:+.2f}, {100*hi:+.2f}] |")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("rows", type=Path)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--analysis", type=Path, required=True, help="2.7.5 models/analysis directory")
    args = parser.parse_args()
    rows = Rows(json.loads(args.rows.read_text()))
    if rows.meta["bundle"]["model_version"] != "2.7.5" or not all(
        r["group"] and r["group_from_manifest"] for r in rows.rows
    ):
        raise ValueError("this analysis needs 2.7.5 recordings with complete manifest groups")
    votes, unanimous = candidates(rows)
    parts = slices(rows, args.manifest, args.analysis)
    boot = Boot(rows.groups, 2000, seed=275)
    fixed, cv, picks, seed_acc = cross_validate(rows, votes, parts, boot)
    print("seed accuracy", [float(x) for x in seed_acc])
    index = choose(fixed, np.ones(len(votes), bool))[0]
    print("full-data choice", list(votes)[index])
    print("area minus w=6 accuracy", fmt(fixed["accuracy"][:, list(votes).index("area")] -
                                        fixed["accuracy"][:, list(votes).index("w=6")], True))
    for name, choices in picks.items():
        print(name, Counter(choices), choices)
    print("| policy | accuracy | disease5 | R healthy | P healthy | fire | strong | R scorch | R nutrient |")
    for label, scores in (("fixed", fixed), *cv.items()):
        for i, name in enumerate(votes if label == "fixed" else ["CV " + label]):
            print("|", name, "|", " | ".join(fmt(scores[k][:, i] - fixed[k][:, 0], True)
                  for k in ("accuracy", "disease5", "R healthy", "P healthy", "fire", "strong",
                            "R leaf_scorch_underwatering", "R nutrient_deficiency")), "|")
    print("| metric | n | equal | CV | CV delta | fixed area | fixed area delta |")
    for k, base in fixed.items():
        chosen = cv["joint"][k][:, 0]
        area = base[:, list(votes).index("area")]
        n = parts[k].sum() if k in parts else ""
        print(f"| {k} | {n} | {fmt(base[:, 0])} | {fmt(chosen)} | {fmt(chosen-base[:, 0], True)} "
              f"| {fmt(area)} | {fmt(area-base[:, 0], True)} |")
    print("| slice bin | n | helped | hurt | mean minus frame |")
    describe(rows, votes, unanimous, boot)


if __name__ == "__main__":
    main()
