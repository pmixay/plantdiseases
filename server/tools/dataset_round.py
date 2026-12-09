#!/usr/bin/env python3
"""One supplement collection round, end to end.

The supplement (Kaggle ``maxayyt5/houseplant-disease-eval-supplement``) grows
in rounds: collect candidate photos, drop the objective defects, have agents
review what is left, box every visible leaf, then build the next revision.
Every step is a subcommand; the judgement steps (triage, review, box fixing)
are done by agents reading the contact sheets and briefs this tool writes.

1. ``harvest se|ddg``: candidates from gardening.stackexchange.com question
   photos (CC BY-SA, the asker's own plant) or DuckDuckGo image search (needs
   ``pip install ddgs``). Writes ``<out>/<class>/`` plus ``meta.jsonl`` (page
   and image URL per photo). ``--skip-pages`` takes earlier manifests and meta
   files: a page already used is a family already counted.
2. ``screen``: drops only objective defects (unreadable, short side under
   ``COLLECTION_MIN_SIDE``, under the server's blur floor, near-duplicate in
   the batch, of a reference corpus (``--against``) or of the OOD benchmark
   (``--bench``, exit 2)); sorts the rest into review buckets from colour
   measures; enforces the synthetic cap (exit 3). ``--sift`` also catches crops
   and re-encodes (slow: run it on the triage survivors).
3. ``sheets``: numbered contact sheets plus ``index.csv`` for triage (9 per
   sheet) or review (4 per sheet). ``brief triage|review|boxes|cleanup``
   prints the instructions for the agents that read them.
4. ``boxes draft``: leaf-detector drafts (full frame, mirror and four
   overlapping tiles, merged with NMS) into a work folder; ``boxes
   info|show|zoom|add|edit|del|clear|done|list`` is the editor the box agents
   use (percent coordinates on a gridded render); ``boxes export`` writes the
   YOLO label files and the list of label files to delete (``unboxable``).
5. ``merge``: review verdicts (JSONL) plus meta and labels become manifest
   rows: rejects leave, disputed rows are ``train_only`` with confidence capped
   at ``DISPUTED_MAX_CONFIDENCE``, agreed real photos are ``eval_ok``, one
   capture family per plant/session or source page, and a family never holds
   both an ``eval_ok`` and a ``train_only`` row.
6. ``build``: previous revision + relabel patch + merged batches -> the next
   revision's tree (images hard-linked, labels copied, one manifest). Then run
   ``filter_supplement.py`` on it and publish its report as ``manifest.csv``.

The gates shared with the server are copies, so the tool also runs from a bare
checkout of this file; ``tests/test_dataset_round.py`` fails if they drift.
Only ``boxes draft`` imports server code (the detector).

Typical round::

    python dataset_round.py harvest se --out r/raw --skip-pages old/manifest.csv
    python dataset_round.py screen --root r/raw --out r/screen --against supp/ --bench bench/
    python dataset_round.py sheets --root r/raw --screen r/screen.csv --out r/triage --per-sheet 9
    python dataset_round.py brief triage --dir r/triage      # hand to triage agents
    python dataset_round.py sheets --root r/raw --keep r/triage/kept.txt --out r/review --per-sheet 4
    python dataset_round.py brief review --dir r/review      # hand to review agents
    python dataset_round.py boxes draft --root r/raw --models models/ --files r/review/agreed.txt --work r/boxes
    python dataset_round.py brief boxes --dir r/boxes        # hand to box agents
    python dataset_round.py boxes export --work r/boxes --out r/labels
    python dataset_round.py merge --root r/raw --verdicts r/review/verdicts*.jsonl \\
        --meta r/raw/meta.jsonl --labels r/labels --batch v10_web --out r/merged
    python dataset_round.py build --prev supp/ --batch r/merged/manifest.csv:r/raw:r/merged/labels --out v10/
"""

from __future__ import annotations

import argparse
import csv
import glob
import hashlib
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageOps

# ── Gates shared with the server (pinned by tests/test_dataset_round.py) ──
COLLECTION_MIN_SIDE = 384      # tools/filter_supplement.COLLECTION_MIN_SIDE
BLUR_LAPLACIAN_FLOOR = 50.0    # pipeline.BLUR_LAPLACIAN_FLOOR
BLUR_DOWNSCALE = 320           # pipeline.BLUR_DOWNSCALE
BLUR_EXEMPT = frozenset({"not_a_plant"})
PHASH_MAX_HAMMING = 6          # docs/DATASET_LABELING_PLAN.md "Image gates"
SIFT_RATIO_TEST = 0.75         # tools/build_ood_benchmark.SIFT_*
SIFT_RANSAC_REPROJ_THRESHOLD = 5.0
SIFT_MIN_HOMOGRAPHY_INLIERS = 30
# Drop only at this many inliers; 30-79 is flagged, not dropped. On the first v9
# batch every real copy or same-session sibling of a v8 photo scored 96 or more,
# and one unrelated photo (blinds next to a calathea) scored 47.
SIFT_DROP_INLIERS = 80

HEAD_CLASSES = (
    "gray_mold_botrytis", "healthy", "leaf_scorch_underwatering", "leaf_spot",
    "not_a_plant", "nutrient_deficiency", "pests", "powdery_mildew", "viral_disease",
)
IMG_EXTS = frozenset({".jpg", ".jpeg", ".png", ".webp", ".bmp"})
BOXES_REQUIRED = frozenset({"leaf_scorch_underwatering", "leaf_spot", "pests", "gray_mold_botrytis"})
SYNTHETIC_MAX_SHARE = 0.05
# Families a round still needs, CLASS=N via --targets (none by default).
DEFAULT_TARGETS: dict[str, int] = {}

# ── Colour measures (screening only; nothing is admitted or rejected on them) ──
ANALYSIS_SIDE = 384
BROWN_BAND = 0.08             # brown counts within this share of the short side of green
NO_DAMAGE_BELOW = 0.003        # brown_frac under this: no visible damage
EARLY_MAX_BROWN = 0.08         # scorch at or under this, mostly at the edge: early
LATE_MIN_BROWN = 0.25          # scorch at or over this: end-stage
EDGE_MIN_SHARE = 0.6           # brown mostly in patches touching the outline
SPOT_MAX_EDGE_SHARE = 0.5      # brown mostly inside the blade
HEALTHY_SCORCH_MAX_BROWN = 0.15


def variance_of_laplacian(img: Image.Image, max_side: int = BLUR_DOWNSCALE) -> float:
    """Copy of ``pipeline._variance_of_laplacian`` (same downscale, kernel, ring)."""
    w, h = img.size
    if w <= 0 or h <= 0:
        return 0.0
    scale = max_side / float(max(w, h))
    if scale < 1.0:
        img = img.resize((max(1, int(w * scale)), max(1, int(h * scale))), Image.Resampling.BILINEAR)
    gray = np.asarray(img.convert("L"), dtype=np.float32)
    if gray.size == 0:
        return 0.0
    lap = (-4.0 * gray + np.roll(gray, -1, axis=0) + np.roll(gray, 1, axis=0)
           + np.roll(gray, -1, axis=1) + np.roll(gray, 1, axis=1))
    inner = lap[1:-1, 1:-1]
    return float(inner.var()) if inner.size else 0.0


def parse_yolo(text: str) -> tuple[list[tuple[float, float, float, float]], bool]:
    """Boxes ``(cx, cy, w, h)`` from a YOLO label file, and whether every row was valid.

    Polygon rows are reduced to their bounding box and a trailing confidence is
    ignored, as notebook §2 does."""
    boxes: list[tuple[float, float, float, float]] = []
    ok = True
    for line in text.splitlines():
        parts = line.split()
        if not parts:
            continue
        try:
            values = [float(p) for p in parts[1:]]
        except ValueError:
            ok = False
            continue
        if len(values) in (4, 5):
            cx, cy, bw, bh = values[:4]
        elif len(values) >= 6 and len(values) % 2 == 0:
            xs, ys = values[0::2], values[1::2]
            cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2
            bw, bh = max(xs) - min(xs), max(ys) - min(ys)
        else:
            ok = False
            continue
        if not (0 <= cx - bw / 2 + 1e-6 and cx + bw / 2 <= 1 + 1e-6
                and 0 <= cy - bh / 2 + 1e-6 and cy + bh / 2 <= 1 + 1e-6 and bw > 0 and bh > 0):
            ok = False
            continue
        boxes.append((cx, cy, bw, bh))
    return boxes, ok


def colour_measures(img: Image.Image, boxes: list[tuple[float, float, float, float]]) -> dict[str, Any]:
    """``brown_frac``, ``edge_share``, ``n_lesions``, ``yellow_frac``, ``leaf_frac``, ``sat_mean``.

    Leaf pixels are green ones plus brown ones within a band of green tissue
    (``BROWN_BAND`` of the short side): necrosis borders living tissue, while a
    pot, a hand or a floor only contributes the strip where it meets a leaf.
    Measured on the first v9 batch against manual verdicts, the band halved the
    early-scorch photos sent to ``late`` (4 -> 2 of 19) next to counting whole
    brown patches; no colour rule reached more than ~2 in 3 right in
    ``early_fast``, which is why buckets order the review and decide nothing.
    A brown patch is "edge" when it reaches the outline of the leaf area."""
    import cv2

    rgb = img.convert("RGB")
    w, h = rgb.size
    scale = min(1.0, ANALYSIS_SIDE / float(max(w, h)))
    if scale < 1.0:
        rgb = rgb.resize((max(1, int(w * scale)), max(1, int(h * scale))), Image.Resampling.BILINEAR)
    hsv = np.asarray(rgb.convert("HSV"), dtype=np.float32) / 255.0
    hue, sat, val = hsv[..., 0] * 360.0, hsv[..., 1], hsv[..., 2]
    hh, ww = hue.shape
    region = np.zeros((hh, ww), dtype=bool)
    if boxes:
        for cx, cy, bw, bh in boxes:
            x0, x1 = int((cx - bw / 2) * ww), int(np.ceil((cx + bw / 2) * ww))
            y0, y1 = int((cy - bh / 2) * hh), int(np.ceil((cy + bh / 2) * hh))
            region[max(0, y0):min(hh, y1), max(0, x0):min(ww, x1)] = True
    else:
        region[:] = True
    green = region & (hue >= 35) & (hue <= 170) & (sat >= 0.18) & (val >= 0.15)
    yellow = green & (hue < 60) & (sat >= 0.25) & (val >= 0.3)
    brown = region & ((hue < 35) | (hue >= 345)) & (sat >= 0.20) & (val >= 0.10) & (val <= 0.88)
    out: dict[str, Any] = {
        "sat_mean": round(float(sat[region].mean()) if region.any() else 0.0, 4),
        "leaf_frac": 0.0, "brown_frac": 0.0, "edge_share": 0.0, "n_lesions": 0, "yellow_frac": 0.0,
    }
    if green.sum() < 0.005 * region.sum():
        out["leaf_frac"] = round(float(green.sum()) / max(1, int(region.sum())), 4)
        return out
    k = max(3, int(BROWN_BAND * min(hh, ww)) | 1)
    kept = brown & (cv2.dilate(green.astype(np.uint8), np.ones((k, k), np.uint8)) > 0)
    leaf = green | kept
    rk = max(3, int(0.03 * min(hh, ww)) | 1)
    rim = leaf & ~(cv2.erode(leaf.astype(np.uint8), np.ones((rk, rk), np.uint8)) > 0)
    n, labels, stats, _ = cv2.connectedComponentsWithStats(kept.astype(np.uint8), connectivity=8)
    on_rim = set(np.unique(labels[kept & rim]).tolist())
    brown_px = int(kept.sum())
    edge_px = sum(int(stats[i, cv2.CC_STAT_AREA]) for i in range(1, n) if i in on_rim)
    out.update({
        "leaf_frac": round(float(leaf.sum()) / max(1, int(region.sum())), 4),
        "brown_frac": round(brown_px / max(1, int(leaf.sum())), 4),
        "edge_share": round(edge_px / brown_px, 4) if brown_px else 0.0,
        "n_lesions": sum(1 for i in range(1, n) if stats[i, cv2.CC_STAT_AREA] >= 4),
        "yellow_frac": round(float(yellow.sum()) / max(1, int(leaf.sum())), 4),
    })
    return out


def bucket_for(cls: str, m: dict[str, Any]) -> str:
    """Review bucket: an ordering hint for the reviewer, never a verdict."""
    bf, edge = m["brown_frac"], m["edge_share"]
    if m["leaf_frac"] == 0.0 or (bf == 0.0 and m["n_lesions"] == 0 and m["leaf_frac"] < 0.005):
        return "no_leaf_found"
    if cls == "leaf_scorch_underwatering":
        if bf < NO_DAMAGE_BELOW:
            return "no_visible_damage"
        if bf <= EARLY_MAX_BROWN and edge >= EDGE_MIN_SHARE:
            return "early_fast"
        if bf >= LATE_MIN_BROWN:
            return "late"
        return "review"
    if cls == "leaf_spot":
        if bf < NO_DAMAGE_BELOW:
            return "no_visible_damage"
        if edge < SPOT_MAX_EDGE_SHARE and m["n_lesions"] >= 2:
            return "spots_fast"
        if edge >= EDGE_MIN_SHARE:
            return "edge_damage_check"
        return "review"
    if cls == "healthy":
        if bf < NO_DAMAGE_BELOW:
            return "clean"
        if bf <= HEALTHY_SCORCH_MAX_BROWN and edge >= EDGE_MIN_SHARE:
            return "scorch_candidate"
        return "review"
    return "review"


STRATUM_HINT = {"early_fast": "scorch, early/dull", "spots_fast": "leaf_spot, houseplant"}


def _phash_variants(img: Image.Image) -> list[int]:
    """pHash of the image and its 7 rotations/mirrors, as ints (identity first)."""
    import imagehash

    variants = [img, img.rotate(90, expand=True), img.rotate(180), img.rotate(270, expand=True)]
    variants += [ImageOps.mirror(v) for v in variants]
    return [int(str(imagehash.phash(v)), 16) for v in variants]


def _hamming(a: int, b: int) -> int:
    return (a ^ b).bit_count()


def _load(path: Path) -> Image.Image:
    with Image.open(path) as im:
        return ImageOps.exif_transpose(im).convert("RGB")


def _reference_hashes(roots: list[Path], workers: int) -> list[tuple[str, int]]:
    paths = [p for root in roots for p in sorted(root.rglob("*")) if p.suffix.lower() in IMG_EXTS]

    def one(p: Path) -> tuple[str, int] | None:
        try:
            return str(p), _phash_variants(_load(p))[0]
        except Exception:  # noqa: BLE001 - an unreadable reference file just isn't compared
            return None

    with ThreadPoolExecutor(workers) as ex:
        return [r for r in ex.map(one, paths) if r is not None]


def _sift_matches(cands: list[Path], refs: list[Path], workers: int) -> dict[str, tuple[str, int]]:
    """Best reference match per candidate by SIFT votes + RANSAC inliers (crops, re-encodes).

    pHash misses crops and letterboxed copies: in the first v9 batch it found 9
    of 16 copies already in v8; this pass found the other 7."""
    import cv2

    sift = cv2.SIFT_create(nfeatures=600)

    def feats(p: Path) -> tuple[np.ndarray, np.ndarray | None]:
        try:
            img = _load(p)
            img.thumbnail((640, 640))
            kp, des = sift.detectAndCompute(cv2.cvtColor(np.asarray(img), cv2.COLOR_RGB2GRAY), None)
            return np.float32([k.pt for k in kp]) if kp else np.zeros((0, 2), np.float32), des
        except Exception:  # noqa: BLE001
            return np.zeros((0, 2), np.float32), None

    with ThreadPoolExecutor(workers) as ex:
        rf = list(ex.map(feats, refs))
        cf = list(ex.map(feats, cands))
    owners = [i for i, (_, d) in enumerate(rf) if d is not None and len(d)]
    if not owners:
        return {}
    descs = np.concatenate([rf[i][1] for i in owners]).astype(np.float32)  # type: ignore[misc]
    owner_of = np.concatenate([np.full(len(rf[i][1]), i) for i in owners])  # type: ignore[arg-type]
    flann = cv2.FlannBasedMatcher({"algorithm": 1, "trees": 4}, {"checks": 64})
    flann.add([descs])
    flann.train()
    bf = cv2.BFMatcher(cv2.NORM_L2)
    out: dict[str, tuple[str, int]] = {}
    for path, (pts, des) in zip(cands, cf, strict=True):
        if des is None or len(des) < 4:
            continue
        votes: Counter[int] = Counter()
        for pair in flann.knnMatch(des.astype(np.float32), k=2):
            if len(pair) == 2 and pair[0].distance < SIFT_RATIO_TEST * pair[1].distance:
                votes[int(owner_of[pair[0].trainIdx])] += 1
        best = (None, 0)
        for j, _ in votes.most_common(5):
            rpts, rdes = rf[j]
            good = [a for pair in bf.knnMatch(des, rdes, k=2) if len(pair) == 2
                    for a, b in [pair] if a.distance < SIFT_RATIO_TEST * b.distance]
            if len(good) < 4:
                continue
            _, mask = cv2.findHomography(
                pts[[g.queryIdx for g in good]].reshape(-1, 1, 2),
                rpts[[g.trainIdx for g in good]].reshape(-1, 1, 2),
                cv2.RANSAC, SIFT_RANSAC_REPROJ_THRESHOLD)
            inliers = 0 if mask is None else int(mask.sum())
            if inliers > best[1]:
                best = (str(refs[j]), inliers)
        if best[0] is not None and best[1] >= SIFT_MIN_HOMOGRAPHY_INLIERS:
            out[str(path)] = (best[0], best[1])
    return out


def _truthy(value: str | None) -> bool:
    return (value or "").strip().lower() in {"1", "true", "yes", "y"}


def _read_meta(meta: Path | None, where: list[str]) -> dict[str, dict[str, str]] | None:
    if meta is None:
        return None
    with meta.open(newline="", encoding="utf-8-sig") as fh:  # tolerate a byte-order mark
        rows = list(csv.DictReader(fh))
    filters = [w.split("=", 1) for w in where]
    keep = {}
    for r in rows:
        if all((r.get(k) or "").strip() == v for k, v in filters):
            keep[(r.get("filename") or "").strip().replace("\\", "/")] = r
    return keep


def screen(root: Path, *, meta: dict[str, dict[str, str]] | None = None, meta_filters: bool = False,
           only_classes: set[str] | None = None, against: list[Path] | None = None,
           bench: Path | None = None, sift: bool = False, workers: int = 8) -> list[dict[str, Any]]:
    """Screen every photo under ``root/<class>/``; returns one dict per photo.

    ``meta`` adds per-photo columns (a photo without a meta row is still
    screened); with ``meta_filters`` only photos whose meta row passed the
    ``--where`` filters are screened."""
    paths = sorted(p for p in root.rglob("*") if p.suffix.lower() in IMG_EXTS
                   and p.relative_to(root).parts[0] in HEAD_CLASSES)
    if only_classes:
        paths = [p for p in paths if p.relative_to(root).parts[0] in only_classes]
    if meta is not None and meta_filters:
        paths = [p for p in paths if p.relative_to(root).as_posix() in meta]

    def probe(p: Path) -> dict[str, Any]:
        rel = p.relative_to(root).as_posix()
        cls = rel.split("/", 1)[0]
        row: dict[str, Any] = {"filename": rel, "class": cls, "verdict": "keep", "flags": []}
        label = p.with_suffix(".txt")
        boxes: list[tuple[float, float, float, float]] = []
        if label.exists():
            boxes, ok = parse_yolo(label.read_text(encoding="utf-8", errors="replace"))
            if not ok:
                row["flags"].append("bad_box_rows")
        row["n_boxes"] = len(boxes)
        try:
            img = _load(p)
        except Exception:  # noqa: BLE001 - unreadable is a verdict, not a crash
            row["verdict"] = "drop:corrupt"
            return row
        short = min(img.size)
        blur = variance_of_laplacian(img)
        row.update({"short_side": short, "blur": round(blur, 1)})
        row["_hashes"] = _phash_variants(img)
        row["phash"] = f"{row['_hashes'][0]:016x}"
        if short < COLLECTION_MIN_SIDE:
            row["verdict"] = "drop:too_small"
        elif cls not in BLUR_EXEMPT and blur < BLUR_LAPLACIAN_FLOOR:
            row["verdict"] = "drop:blurry"
        row.update(colour_measures(img, boxes))
        row["bucket"] = bucket_for(cls, row)
        if cls in BOXES_REQUIRED and not boxes:
            row["flags"].append("needs_boxes")
        return row

    with ThreadPoolExecutor(workers) as ex:
        rows = list(ex.map(probe, paths))

    # Inside the batch: keep the first copy of any near-duplicate cluster. A copy
    # filed under another class is a label contradiction: it is dropped as such
    # and the kept copy is flagged, so the reviewer settles the label.
    kept_hashes: list[tuple[int, dict[str, Any]]] = []
    for row in rows:
        if "_hashes" not in row:
            continue
        hit = next((first for h, first in kept_hashes
                    if min(_hamming(v, h) for v in row["_hashes"]) <= PHASH_MAX_HAMMING), None)
        if hit is not None and row["verdict"] == "keep":
            same = hit["class"] == row["class"]
            row["verdict"] = "drop:dup_in_batch" if same else "drop:dup_other_class"
            row["dup_of"] = hit["filename"]
            if not same and "dup_in_other_class" not in hit["flags"]:
                hit["flags"].append("dup_in_other_class")
        else:
            kept_hashes.append((row["_hashes"][0], row))

    for kind, roots in (("bench_leak", [bench] if bench else []), ("dup_of_reference", against or [])):
        if not roots:
            continue
        refs = _reference_hashes(roots, workers)
        for row in rows:
            if "_hashes" not in row or not row["verdict"].startswith("keep"):
                continue
            hit = next((name for name, h in refs
                        if min(_hamming(v, h) for v in row["_hashes"]) <= PHASH_MAX_HAMMING), None)
            if hit:
                row["verdict"], row["dup_of"] = f"drop:{kind}", hit
    if sift and against:
        refs_paths = [p for r in against for p in sorted(r.rglob("*")) if p.suffix.lower() in IMG_EXTS]
        cand = [root / row["filename"] for row in rows if row["verdict"] == "keep"]
        for path, (ref, inliers) in _sift_matches(cand, refs_paths, workers).items():
            row = next(r for r in rows if root / r["filename"] == Path(path))
            row["dup_of"] = f"{ref} (sift {inliers})"
            if inliers >= SIFT_DROP_INLIERS:
                row["verdict"] = "drop:dup_of_reference"
            else:  # a weaker geometric match can be repetitive texture: the reviewer decides
                row["flags"].append("possible_copy_of_reference")

    for row in rows:
        m = (meta or {}).get(row["filename"], {})
        row["synthetic"] = int(_truthy(m.get("synthetic")) or Path(row["filename"]).name.startswith("syn_"))
        row["capture_family_id"] = (m.get("capture_family_id") or "").strip()
        row["stratum_candidate"] = STRATUM_HINT.get(row.get("bucket", ""), "")
        # Synthetic photos never grade a model; everything else may, after review.
        row["split_hint"] = "train_only" if row["synthetic"] else "eval_ok"
        row["first_seen_model_version"] = "never"
        row.pop("_hashes", None)
        row["flags"] = ";".join(row["flags"])
        for key, value in m.items():
            row.setdefault(f"meta_{key}", value)
    return rows


def summarise(rows: list[dict[str, Any]], targets: dict[str, int]) -> dict[str, Any]:
    kept = [r for r in rows if r["verdict"] == "keep"]
    synthetic = sum(r["synthetic"] for r in kept)
    families: dict[str, dict[str, set[str]]] = defaultdict(lambda: defaultdict(set))
    for r in kept:
        families[r["class"]][r.get("bucket", "")].add(r["capture_family_id"] or r["filename"])
    progress = {}
    for cls, needed in targets.items():
        fast = "early_fast" if cls == "leaf_scorch_underwatering" else "spots_fast"
        fam = families.get(cls, {})
        all_fams = set().union(*fam.values()) if fam else set()
        progress[cls] = {
            "families_still_needed_before_batch": needed,
            "kept_families": len(all_fams),
            "fast_track_families": len(fam.get(fast, set())),
            "left_if_all_kept_pass_review": max(0, needed - len(all_fams)),
        }
    return {
        "photos": len(rows),
        "kept": len(kept),
        "verdicts": dict(Counter(r["verdict"] for r in rows)),
        "buckets_kept": {c: dict(Counter(r.get("bucket", "") for r in kept if r["class"] == c))
                         for c in sorted({r["class"] for r in kept})},
        "flags_kept": dict(Counter(f for r in kept for f in r["flags"].split(";") if f)),
        "synthetic_kept": synthetic,
        "synthetic_share": round(synthetic / len(kept), 4) if kept else 0.0,
        "synthetic_max_share": SYNTHETIC_MAX_SHARE,
        "targets": progress,
    }


MANIFEST_FIRST = ["filename", "class", "split_hint", "first_seen_model_version", "capture_family_id",
                  "stratum_candidate", "synthetic", "verdict", "dup_of", "bucket", "flags", "brown_frac",
                  "edge_share", "n_lesions", "yellow_frac", "leaf_frac", "sat_mean", "n_boxes", "short_side", "blur", "phash"]


def write_outputs(rows: list[dict[str, Any]], summary: dict[str, Any], out: Path) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    extra = sorted({k for r in rows for k in r} - set(MANIFEST_FIRST))
    with out.with_suffix(".csv").open("w", newline="", encoding="utf-8") as fh:  # no BOM
        writer = csv.DictWriter(fh, fieldnames=MANIFEST_FIRST + extra, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)
    out.with_suffix(".json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")


def contact_sheets(root: Path, rows: list[dict[str, Any]], out_dir: Path, per_sheet: int = 12) -> int:
    """JPEG grids per class/bucket (boxes drawn, measures labelled) for the reviewer."""
    out_dir.mkdir(parents=True, exist_ok=True)
    groups: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for r in rows:
        key = f"{r['class']}__{r.get('bucket') or 'none'}" if r["verdict"] == "keep" else f"{r['class']}__dropped"
        groups[key].append(r)
    tile, cols, written = 360, 4, 0
    for key, items in sorted(groups.items()):
        for start in range(0, len(items), per_sheet):
            chunk = items[start:start + per_sheet]
            sheet_rows = (len(chunk) + cols - 1) // cols
            sheet = Image.new("RGB", (cols * tile, sheet_rows * (tile + 34)), "white")
            draw = ImageDraw.Draw(sheet)
            for i, r in enumerate(chunk):
                x, y = (i % cols) * tile, (i // cols) * (tile + 34)
                try:
                    img = _load(root / r["filename"])
                except Exception:  # noqa: BLE001
                    continue
                img.thumbnail((tile, tile))
                label = (root / r["filename"]).with_suffix(".txt")
                if label.exists():
                    d = ImageDraw.Draw(img)
                    for cx, cy, bw, bh in parse_yolo(label.read_text(encoding="utf-8", errors="replace"))[0]:
                        iw, ih = img.size
                        d.rectangle([(cx - bw / 2) * iw, (cy - bh / 2) * ih, (cx + bw / 2) * iw,
                                     (cy + bh / 2) * ih], outline=(255, 0, 255), width=3)
                sheet.paste(img, (x, y + 34))
                name = Path(r["filename"]).name
                draw.text((x + 4, y + 2), name[:44], fill="black")
                draw.text((x + 4, y + 16), f"{r['verdict']} bf={r.get('brown_frac', '')} "
                                           f"edge={r.get('edge_share', '')} {r['flags']}"[:60], fill="black")
            sheet.save(out_dir / f"{key}_{start // per_sheet:03d}.jpg", quality=85)
            written += 1
    return written



# ── Review policy ────────────────────────────────────────────────────────────
STRATUM_EARLY_SCORCH = "scorch, early/dull"
STRATUM_HOUSEPLANT_SPOT = "leaf_spot, houseplant"
DISPUTED_MAX_CONFIDENCE = 0.79   # disputed rows never pass the 0.80 eval floor
VERIFIED_BY = "agent:claude-opus"
MANIFEST_COLUMNS = [
    "filename", "class", "role", "subject_domain", "split_hint", "first_seen_model_version",
    "capture_family_id", "stratum", "synthetic", "verified_by", "adjudication_status",
    "adjudication_note", "confidence", "source_url", "image_url", "creator", "license_id",
    "immutable_source_id", "acquisition_batch_id", "sha256", "notes",
]


def _read_csv(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8-sig") as fh:
        return list(csv.DictReader(fh))


def _write_csv(path: Path, rows: list[dict[str, Any]], columns: list[str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as fh:  # no BOM
        writer = csv.DictWriter(fh, fieldnames=columns, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)


def _read_jsonl(paths: list[Path]) -> list[dict[str, Any]]:
    out = []
    for path in paths:
        for line in path.read_text(encoding="utf-8").splitlines():
            if line.strip():
                out.append(json.loads(line))
    return out


def _expand(patterns: list[str]) -> list[Path]:
    """Paths from arguments that may be globs (the shell may not expand them)."""
    out: list[Path] = []
    for pattern in patterns:
        hits = sorted(glob.glob(pattern))
        out += [Path(h) for h in hits] if hits else [Path(pattern)]
    return out


# ── 1. Harvest ───────────────────────────────────────────────────────────────
USER_AGENT = "Mozilla/5.0 (compatible; plantdiseases-dataset-round)"
HARVEST_MIN_BYTES = 8000
SE_API = "https://api.stackexchange.com/2.3/search/advanced"
SE_QUERIES = (
    "brown tips", "brown leaf tips", "tips turning brown", "brown edges leaves", "crispy edges",
    "crispy tips", "dry tips", "tip burn", "brown margins", "peace lily brown", "fertilizer burn leaves",
    "salt burn leaves", "underwatering brown", "money tree brown leaves", "rubber plant brown edges",
)
DDG_PLANTS = (
    "peace lily", "spider plant", "dracaena", "calathea", "parlor palm", "areca palm", "snake plant",
    "philodendron", "pothos", "zz plant", "rubber plant", "fiddle leaf fig", "bird of paradise",
    "aloe vera", "yucca", "anthurium", "chinese evergreen", "dieffenbachia", "monstera", "alocasia",
    "orchid", "ponytail palm", "money tree", "cordyline", "peperomia", "english ivy", "boston fern",
    "hoya", "maranta prayer plant", "kentia palm", "croton", "schefflera", "jade plant",
)
DDG_QUERIES = tuple(f"{p} brown leaf tips" for p in DDG_PLANTS) + (
    "houseplant brown leaf tips close up", "crispy brown leaf tips houseplant",
    "fertilizer burn leaf tips houseplant", "fluoride burn leaf tips", "low humidity brown leaf tips",
    "salt build up brown leaf tips", "brown leaf edges houseplant",
)


def page_key(url: str | None) -> str:
    """A source page as one family key: scheme, query and fragment dropped; a
    Reddit post (any subreddit or slug) and a Stack Exchange question by id."""
    u = (url or "").strip().split("#", 1)[0].split("?", 1)[0].rstrip("/").lower()
    m = re.search(r"reddit\.com/r/[^/]+/comments/([a-z0-9]+)", u)
    if m:
        return "reddit:" + m.group(1)
    m = re.search(r"(\w+)\.stackexchange\.com/(?:questions|q)/(\d+)", u)
    if m:
        return f"stackexchange:{m.group(1)}:{m.group(2)}"
    return re.sub(r"^https?://(www\.)?", "", u)


def used_pages(paths: list[Path]) -> set[str]:
    """Page keys already taken by earlier manifests (CSV) or harvest meta (JSONL)."""
    keys: set[str] = set()
    for path in paths:
        rows: list[dict[str, Any]] = (_read_jsonl([path]) if path.suffix == ".jsonl" else _read_csv(path))
        for r in rows:
            for col in ("source_url", "page_url"):
                if r.get(col):
                    keys.add(page_key(r[col]))
    keys.discard("")
    return keys


def _http_get(url: str, timeout: float = 30.0) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept-Encoding": "identity"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:  # noqa: S310 - fixed https endpoints and image URLs
        return resp.read()


def _save_image(data: bytes, dst_stem: Path) -> Path | None:
    """Write ``data`` under ``dst_stem`` with its real extension if it decodes as an image."""
    if len(data) < HARVEST_MIN_BYTES:
        return None
    import io

    try:
        with Image.open(io.BytesIO(data)) as im:
            fmt = (im.format or "").lower()
            im.verify()
    except Exception:  # noqa: BLE001 - not an image: skip it
        return None
    ext = {"jpeg": ".jpg", "png": ".png", "webp": ".webp"}.get(fmt)
    if ext is None:
        return None
    dst = dst_stem.with_suffix(ext)
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(data)
    return dst


def se_body_images(body: str, limit: int = 3) -> list[str]:
    """Stack Exchange image URLs embedded in a post body, in order, deduplicated."""
    found = re.findall(r'<img[^>]+src="(https://i\.(?:stack\.imgur\.com|sstatic\.net)/[A-Za-z0-9]+\.'
                       r'(?:jpe?g|png|webp))"', body)
    return list(dict.fromkeys(found))[:limit]


def harvest_se(out: Path, cls: str, queries: tuple[str, ...] | list[str], skip: set[str], *,
               site: str = "gardening", pages: int = 2, per_question: int = 3) -> int:
    """Question-body photos (the asker's own plant), at most ``per_question`` each."""
    import html

    meta = (out / "meta.jsonl").open("a", encoding="utf-8")
    seen: set[str] = set(skip)
    saved = 0
    for q in queries:
        for page in range(1, pages + 1):
            params = {"site": site, "q": q, "filter": "withbody", "pagesize": 100, "page": page,
                      "order": "desc", "sort": "relevance"}
            data = json.loads(_http_get(SE_API + "?" + urllib.parse.urlencode(params)))
            if data.get("backoff"):
                time.sleep(int(data["backoff"]) + 1)
            for item in data.get("items", []):
                url = f"https://{site}.stackexchange.com/questions/{item['question_id']}"
                if page_key(url) in seen:
                    continue
                seen.add(page_key(url))
                owner = item.get("owner", {})
                for n, img_url in enumerate(se_body_images(item.get("body", ""), per_question), 1):
                    try:
                        dst = _save_image(_http_get(img_url), out / cls / f"se_{item['question_id']}_{n}")
                    except Exception:  # noqa: BLE001 - a dead image link is skipped
                        continue
                    if dst is None:
                        continue
                    meta.write(json.dumps({
                        "filename": f"{cls}/{dst.name}", "source": "stackexchange", "page_url": url,
                        "image_url": img_url, "title": html.unescape(item.get("title", "")),
                        "creator": html.unescape(owner.get("display_name", "")),
                        "license_id": "cc-by-sa-4.0", "query": q}) + "\n")
                    saved += 1
            print(f"se {q!r} p{page}: {saved} saved, quota {data.get('quota_remaining')}", flush=True)
            if not data.get("has_more"):
                break
    meta.close()
    return saved


def harvest_ddg(out: Path, cls: str, queries: tuple[str, ...] | list[str], skip: set[str], *,
                per_query: int = 40, pause: float = 3.0) -> int:
    """DuckDuckGo image results; ``pip install ddgs``. Page = the result's page URL."""
    try:
        from ddgs import DDGS
    except ImportError as exc:
        raise SystemExit("harvest ddg needs the ddgs package: pip install ddgs") from exc
    meta = (out / "meta.jsonl").open("a", encoding="utf-8")
    seen_img: set[str] = set()
    saved = 0
    engine = DDGS()
    for q in queries:
        try:
            results = list(engine.images(q, max_results=per_query))
        except Exception as exc:  # noqa: BLE001 - rate limits: wait and move on
            print(f"ddg {q!r}: search failed ({exc}); waiting", flush=True)
            time.sleep(20)
            continue
        for r in results:
            img_url, page = r.get("image") or "", r.get("url") or ""
            if not img_url or img_url in seen_img or page_key(page) in skip:
                continue
            seen_img.add(img_url)
            name = "ddg_" + hashlib.sha1(img_url.encode()).hexdigest()[:12]
            try:
                dst = _save_image(_http_get(img_url, timeout=25.0), out / cls / name)
            except Exception:  # noqa: BLE001
                continue
            if dst is None:
                continue
            meta.write(json.dumps({"filename": f"{cls}/{dst.name}", "source": "ddg", "page_url": page,
                                   "image_url": img_url, "title": r.get("title", ""), "query": q}) + "\n")
            saved += 1
        print(f"ddg {q!r}: {len(results)} results, {saved} saved so far", flush=True)
        time.sleep(pause)
    meta.close()
    return saved


# ── 3. Contact sheets and agent briefs ───────────────────────────────────────
def _font(size: int) -> ImageFont.ImageFont | ImageFont.FreeTypeFont:
    try:
        return ImageFont.load_default(size=size)
    except TypeError:  # Pillow < 10.1
        return ImageFont.load_default()


def make_sheets(root: Path, files: list[str], out: Path, *, prefix: str, per_sheet: int = 4,
                tile: int | None = None) -> int:
    """Numbered sheets (``sheet_NNN.jpg``) and ``index.csv`` (id, filename, path, sheet)."""
    out.mkdir(parents=True, exist_ok=True)
    cols = 2 if per_sheet <= 4 else 3
    tile = tile or (700 if per_sheet <= 4 else 480)
    font = _font(24)
    tiles, rows = [], []
    for i, rel in enumerate(files):
        pid = f"{prefix}{i + 1:03d}"
        try:
            img = _load(root / rel)
        except Exception:  # noqa: BLE001
            continue
        img.thumbnail((tile, tile))
        t = Image.new("RGB", (tile + 10, tile + 40), "white")
        t.paste(img, (5, 35))
        ImageDraw.Draw(t).text((5, 6), pid, fill="black", font=font)
        tiles.append(t)
        rows.append({"id": pid, "filename": rel, "path": str((root / rel).resolve()),
                     "sheet": f"sheet_{len(rows) // per_sheet + 1:03d}.jpg"})
    for k in range(0, len(tiles), per_sheet):
        chunk = tiles[k:k + per_sheet]
        sheet = Image.new("RGB", (cols * (tile + 10), -(-len(chunk) // cols) * (tile + 40)), "white")
        for j, t in enumerate(chunk):
            sheet.paste(t, ((j % cols) * (tile + 10), (j // cols) * (tile + 40)))
        sheet.save(out / f"sheet_{k // per_sheet + 1:03d}.jpg", quality=82)
    _write_csv(out / "index.csv", rows, ["id", "filename", "path", "sheet"])
    return len(rows)


_SCORCH_RULES = """\
EARLY/DULL SCORCH (stratum "scorch, early/dull"): dry brown necrosis confined to the
leaf tip or margin of a blade that is still green and firm; a thin yellow band is
fine; the brown is under about 5 % of the leaf. Salt or fertiliser tip burn counts.
NOT early: large dry areas or papery dead margins (late scorch: agreed, stratum "");
wilting, mushy or black tissue (rot, cold); torn or cut tips; bleached sun-facing
patches (sunburn); red/orange/purple pigment; yellowing as the main symptom; round
spots inside the blade (leaf_spot); stippling, webbing, insects (pests).
HOUSEPLANT LEAF SPOT (stratum "leaf_spot, houseplant"): brown, black or tan lesions
inside the blade of an indoor plant, often with a dark rim or yellow halo; spot on a
garden plant is agreed with stratum "". Edge-confined browning is scorch, not spot.
Domain: houseplants, garden ornamentals, home-grown edibles; never commercial crops."""

BRIEFS = {
    "triage": f"""Triage brief. Sheets and index.csv are in {{dir}}: read every sheet_NNN.jpg once with
the Read tool (no zoom). Keep a photo when it plausibly shows the round's target;
when in doubt keep. Drop: no plant or no damage, another class, heavy late damage,
diagrams, screenshots, collages, text-heavy, stock/catalogue shots, AI-looking renders.
{_SCORCH_RULES}
Write one JSON line per id to {{dir}}/triage_<you>.jsonl:
{{{{"id": "T001", "keep": true, "why": "2 to 6 words"}}}}""",
    "review": f"""Review brief. Sheets and index.csv are in {{dir}}; open the original at `path` when a
lesion is too small. Judge independently.
{_SCORCH_RULES}
Decide per photo: "agreed" (fits its class AND you would reject it as the confused
class: scorch vs leaf_spot and healthy; spot vs scorch), "disputed" (unsure; best
alternative in suggested_class) or "reject" (another class, or unusable: collage,
screenshot, watermark or text, drawn marks, studio cutout, stock, AI-generated).
Write one JSON line per id to {{dir}}/verdicts_<you>.jsonl:
{{{{"id": "...", "filename": "...", "decision": "agreed|disputed|reject", "stratum": "...",
 "suggested_class": "", "confidence": 0.0, "note": "one plain sentence"}}}}""",
    "boxes": """Box brief. Work folder {dir}; run `python3 {tool} boxes <cmd> --work {dir} ...`
(info, show, zoom X0 Y0 X1 Y1, add X0 Y0 X1 Y1 [...], edit N ..., del N [...], clear,
done complete|unboxable "note", list SHARE). Coordinates are percent of the displayed
photo. Open each render with the Read tool.
Rule: one tight box per individual leaf, whole visible blade, brown tips included,
stems excluded; leaves cut by the frame boxed to the edge; every clear, reasonably
sharp leaf boxed; skip tiny or heavily blurred background leaves. Never a box on a
pot, soil, hand, wall or stem, over several leaves, on half a leaf, or twice on one
leaf. Compound leaves: one box per separable leaflet. More than about 40 crossing
leaves: done unboxable (the photo then trains the classifier only).
Economy: chain each edit with its re-render in one call, at most 4 renders a photo.""",
    "cleanup": """Cleanup brief for crowded photos. Work folder {dir}; same commands as the box
brief. Only repair: delete boxes on non-leaves, split or delete boxes over several
leaves, delete slivers and duplicates, tighten clearly loose boxes. Overlapping boxes
are right when the leaves overlap. Do not add background leaves. At most 3 renders.""",
}


# ── 4. Boxes: detector drafts and the agents' editor ─────────────────────────
DRAFT_FLOOR = 0.25          # detector score that makes a draft box
DRAFT_TILE = 0.6            # tile side as a share of the photo
RENDER_SIDE = 800
_BOX_COLOURS = [(255, 40, 40), (0, 200, 255), (255, 200, 0), (200, 0, 255), (0, 255, 120),
                (255, 120, 0), (255, 0, 160), (120, 255, 0)]


def draft_boxes(img: Image.Image, detector: Any, nms: Any) -> list[tuple[float, float, float, float, float]]:
    """Leaf boxes (x0, y0, x1, y1, score) in pixels: full frame, mirror and four
    overlapping tiles, merged with NMS. Tile boxes cut by an inner tile edge are
    dropped, so a tile only adds leaves it saw whole."""
    W, H = img.size
    found: list[tuple[float, float, float, float, float]] = []

    def run(im: Image.Image, ox: int = 0, oy: int = 0, flip: bool = False,
            tile: tuple[int, int, int, int] | None = None) -> None:
        for d in detector.detect(im)["detections"]:
            x, y, w, h, c = d["x"], d["y"], d["width"], d["height"], d["confidence"]
            if flip:
                x = im.width - x - w
            if tile is not None:
                tx0, ty0, tx1, ty1 = tile
                if ((x <= 4 and tx0 > 0) or (y <= 4 and ty0 > 0) or (x + w >= im.width - 4 and tx1 < W)
                        or (y + h >= im.height - 4 and ty1 < H)):
                    continue
            found.append((x + ox, y + oy, x + w + ox, y + h + oy, c))

    run(img)
    run(ImageOps.mirror(img), flip=True)
    tw, th = int(W * DRAFT_TILE), int(H * DRAFT_TILE)
    for tx0 in (0, W - tw):
        for ty0 in (0, H - th):
            run(img.crop((tx0, ty0, tx0 + tw, ty0 + th)), tx0, ty0, tile=(tx0, ty0, tx0 + tw, ty0 + th))
    if not found:
        return []
    arr = np.array(found, dtype=float)
    keep = nms(arr[:, :4], arr[:, 4], 0.5)
    return [found[i] for i in keep]


def _work_path(work: Path, pid: str) -> Path:
    p = work / "work" / f"{pid}.json"
    if not p.exists():
        raise SystemExit(f"unknown photo id {pid}")
    return p


def _work_load(work: Path, pid: str) -> dict[str, Any]:
    return json.loads(_work_path(work, pid).read_text(encoding="utf-8"))


def _work_save(work: Path, d: dict[str, Any]) -> None:
    (work / "work" / f"{d['pid']}.json").write_text(json.dumps(d, indent=1), encoding="utf-8")


def _norm_box(values: list[str] | list[float]) -> list[float]:
    x0, y0, x1, y1 = (max(0.0, min(100.0, float(v))) for v in values)
    x0, x1 = min(x0, x1), max(x0, x1)
    y0, y1 = min(y0, y1), max(y0, y1)
    if x1 - x0 < 1 or y1 - y0 < 1:
        raise SystemExit(f"box {list(values)} is smaller than 1 % of the photo; check the numbers")
    return [round(x0, 1), round(y0, 1), round(x1, 1), round(y1, 1)]


def boxes_draft(root: Path, files: list[str], models: Path, work: Path, *, prefix: str = "p",
                share_size: int = 10, hints: str = "") -> list[str]:
    """Work files (one JSON per photo, boxes in percent) and shares of ``share_size`` ids."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import detector as det_mod  # server/detector.py

    det = det_mod.LeafDetector(models / "detector.onnx")
    det.min_confidence, det.max_detections = 0.05, 60
    (work / "work").mkdir(parents=True, exist_ok=True)
    (work / "shares").mkdir(exist_ok=True)
    ids = []
    for i, rel in enumerate(files, 1):
        img = _load(root / rel)
        W, H = img.size
        boxes = [[round(x0 / W * 100, 1), round(y0 / H * 100, 1), round(x1 / W * 100, 1), round(y1 / H * 100, 1)]
                 for x0, y0, x1, y1, c in draft_boxes(img, det, det_mod.nms) if c >= DRAFT_FLOOR]
        pid = f"{prefix}_{i:03d}"
        _work_save(work, {"pid": pid, "filename": rel, "path": str((root / rel).resolve()), "w": W, "h": H,
                          "hints": hints or "raw leaf-detector drafts, never checked: expect missed leaves, "
                          "boxes over several leaves and boxes on non-leaves",
                          "boxes": boxes, "start_boxes": [list(b) for b in boxes], "status": None, "note": ""})
        ids.append(pid)
    for k in range(0, len(ids), share_size):
        (work / "shares" / f"s{k // share_size + 1:02d}.txt").write_text("\n".join(ids[k:k + share_size]) + "\n")
    return ids


def render_boxes(work: Path, d: dict[str, Any], region: tuple[float, float, float, float] | None = None) -> Path:
    """The photo with a percent grid and numbered boxes (or a zoomed region of it)."""
    img = _load(Path(d["path"]))
    W, H = img.size
    rx0, ry0, rx1, ry1 = region or (0.0, 0.0, 100.0, 100.0)
    crop = img.crop((int(rx0 / 100 * W), int(ry0 / 100 * H), int(rx1 / 100 * W), int(ry1 / 100 * H)))
    s = RENDER_SIDE / max(crop.size)
    crop = crop.resize((max(1, int(crop.width * s)), max(1, int(crop.height * s))))
    M = 46
    canvas = Image.new("RGB", (crop.width + 2 * M, crop.height + 2 * M), "white")
    canvas.paste(crop, (M, M))
    dr = ImageDraw.Draw(canvas)
    cw, ch, small, big = crop.width, crop.height, _font(20), _font(22)

    def px(xp: float, yp: float) -> tuple[float, float]:
        return M + (xp - rx0) / (rx1 - rx0) * cw, M + (yp - ry0) / (ry1 - ry0) * ch

    span = rx1 - rx0
    major = 10 if span > 50 else 5 if span > 20 else 2
    minor = major / 2 if span > 50 else major
    v = 0.0
    while v <= 100.0001:
        is_major = abs(v / major - round(v / major)) < 1e-6
        label = f"{v:g}"
        if rx0 - 1e-6 <= v <= rx1 + 1e-6:
            x, _ = px(v, ry0)
            if is_major:
                dr.line([x, M, x, M + ch], fill=(0, 0, 0), width=3)
                dr.text((x - 4 * len(label), 6), label, fill="black", font=small)
                dr.text((x - 4 * len(label), M + ch + 16), label, fill="black", font=small)
            dr.line([x, M, x, M + ch], fill=(255, 255, 255) if is_major else (210, 210, 210), width=1)
        if ry0 - 1e-6 <= v <= ry1 + 1e-6:
            _, y = px(rx0, v)
            if is_major:
                dr.line([M, y, M + cw, y], fill=(0, 0, 0), width=3)
                dr.text((4, y - 11), label, fill="black", font=small)
                dr.text((M + cw + 4, y - 11), label, fill="black", font=small)
            dr.line([M, y, M + cw, y], fill=(255, 255, 255) if is_major else (210, 210, 210), width=1)
        v = round(v + minor, 4)
    for n, b in enumerate(d["boxes"], 1):
        x0, y0 = px(b[0], b[1])
        x1, y1 = px(b[2], b[3])
        col = _BOX_COLOURS[(n - 1) % len(_BOX_COLOURS)]
        dr.rectangle([x0, y0, x1, y1], outline=(0, 0, 0), width=6)
        dr.rectangle([x0, y0, x1, y1], outline=col, width=3)
        lx, ly = max(M, min(x0 + 3, M + cw - 30)), max(M, min(y0 + 3, M + ch - 26))
        tb = dr.textbbox((lx, ly), str(n), font=big)
        dr.rectangle([tb[0] - 3, tb[1] - 2, tb[2] + 3, tb[3] + 2], fill=(0, 0, 0))
        dr.text((lx, ly), str(n), fill=col, font=big)
    (work / "render").mkdir(exist_ok=True)
    tag = "full" if region is None else "zoom_" + "_".join(f"{v:g}" for v in region)
    out = work / "render" / f"{d['pid']}_{tag}.jpg"
    canvas.save(out, quality=85)
    return out


def _describe(d: dict[str, Any]) -> str:
    return "\n".join(f"  {n}: [{b[0]:g}, {b[1]:g}, {b[2]:g}, {b[3]:g}]"
                     for n, b in enumerate(d["boxes"], 1)) or "  (no boxes)"


def boxes_command(work: Path, cmd: str, pid: str, args: list[str]) -> str:
    """One editor command; returns what to print. Mutating commands reset the status."""
    if cmd == "list":
        lines = []
        for one in Path(pid).read_text().split():
            d = _work_load(work, one)
            lines.append(f"{one}: {d.get('status') or 'todo'} ({len(d['boxes'])} boxes)")
        return "\n".join(lines)
    d = _work_load(work, pid)
    if cmd == "info":
        return (f"{pid}: {d['filename']}, {d['w']}x{d['h']} px displayed\nhints: {d.get('hints', '')}\n"
                f"status: {d.get('status') or 'todo'}\nboxes (x0, y0, x1, y1 in percent):\n{_describe(d)}")
    if cmd == "show":
        return f"{render_boxes(work, d)}\n{_describe(d)}"
    if cmd == "zoom":
        r = [float(a) for a in args[:4]]
        if len(r) != 4 or r[2] <= r[0] or r[3] <= r[1]:
            raise SystemExit("zoom needs X0 Y0 X1 Y1 with X1 > X0 and Y1 > Y0")
        return str(render_boxes(work, d, (max(0.0, r[0]), max(0.0, r[1]), min(100.0, r[2]), min(100.0, r[3]))))
    if cmd == "done":
        if not args or args[0] not in ("complete", "unboxable"):
            raise SystemExit("done needs complete|unboxable and a note")
        if args[0] == "complete" and not d["boxes"]:
            raise SystemExit("a complete photo needs at least one box")
        d["status"], d["note"] = args[0], " ".join(args[1:])
        _work_save(work, d)
        return f"{pid}: {d['status']}"
    if cmd == "add":
        if not args or len(args) % 4:
            raise SystemExit("add needs groups of 4 numbers")
        d["boxes"] += [_norm_box(args[i:i + 4]) for i in range(0, len(args), 4)]
    elif cmd == "edit":
        n = int(args[0])
        if not 1 <= n <= len(d["boxes"]):
            raise SystemExit(f"no box {n}")
        d["boxes"][n - 1] = _norm_box(args[1:5])
    elif cmd == "del":
        ns = sorted({int(a) for a in args}, reverse=True)
        if any(not 1 <= n <= len(d["boxes"]) for n in ns):
            raise SystemExit("no such box")
        for n in ns:
            d["boxes"].pop(n - 1)
    elif cmd == "clear":
        d["boxes"] = []
    else:
        raise SystemExit(f"unknown boxes command {cmd}")
    d["status"] = None
    _work_save(work, d)
    return _describe(d)


def boxes_export(work: Path, out: Path) -> dict[str, Any]:
    """YOLO labels (``0 cx cy w h``, displayed orientation) for ``complete`` photos,
    ``delete_labels.txt`` for ``unboxable`` ones (no label file = classifier only)."""
    status: Counter[str] = Counter()
    delete: list[str] = []
    for p in sorted((work / "work").glob("*.json")):
        d = json.loads(p.read_text(encoding="utf-8"))
        st = d.get("status") or "open"
        status[st] += 1
        label = (out / d["filename"]).with_suffix(".txt")
        if st == "complete":
            label.parent.mkdir(parents=True, exist_ok=True)
            label.write_text("".join(f"0 {(a + c) / 200:.6f} {(b + e) / 200:.6f} {(c - a) / 100:.6f} {(e - b) / 100:.6f}\n"
                                     for a, b, c, e in d["boxes"]), encoding="utf-8")
        elif st == "unboxable":
            delete.append(Path(d["filename"]).with_suffix(".txt").as_posix())
    out.mkdir(parents=True, exist_ok=True)
    (out / "classes.txt").write_text("plant_leaf\n", encoding="utf-8")
    (out / "delete_labels.txt").write_text("".join(f"{x}\n" for x in delete), encoding="utf-8")
    return {"status": dict(status), "delete_labels": len(delete)}


# ── 5. Merge review into manifest rows ───────────────────────────────────────
def merge_round(root: Path, verdicts: list[dict[str, Any]], meta_rows: list[dict[str, Any]], *,
                labels: Path | None, batch: str, out: Path) -> dict[str, Any]:
    """Manifest rows for one reviewed batch; see the module docstring, step 5."""
    meta = {(r.get("filename") or "").replace("\\", "/"): r for r in meta_rows}
    rows: list[dict[str, Any]] = []
    for v in sorted(verdicts, key=lambda x: x["filename"]):
        if v["decision"] == "reject":
            continue
        fn = v["filename"]
        m = meta.get(fn, {})
        agreed = v["decision"] == "agreed"
        conf = float(v.get("confidence") or 0.0)
        if not agreed:
            conf = min(conf, DISPUTED_MAX_CONFIDENCE)
        alt = v.get("suggested_class") or ""
        synthetic = int(_truthy(m.get("synthetic")) or Path(fn).name.startswith("syn_"))
        page = m.get("source_url") or m.get("page_url") or ""
        family = (m.get("capture_family_id") or "").strip() or (
            "fam_" + hashlib.sha1(f"{batch}|{page_key(page) or fn}".encode()).hexdigest()[:16])
        sha = hashlib.sha256((root / fn).read_bytes()).hexdigest()
        rows.append({
            "filename": fn, "class": fn.split("/", 1)[0], "role": "positive",
            "subject_domain": m.get("subject_domain", ""),
            "split_hint": "eval_ok" if agreed and not synthetic and m.get("split_hint") != "train_only" else "train_only",
            "first_seen_model_version": "never", "capture_family_id": family,
            "stratum": v.get("stratum", "") if agreed else "", "synthetic": synthetic,
            "verified_by": VERIFIED_BY, "adjudication_status": "agreed" if agreed else "disputed",
            "adjudication_note": v.get("note", "") if agreed or not alt else f"possible {alt}: {v.get('note', '')}",
            "confidence": f"{conf:.2f}", "source_url": page, "image_url": m.get("image_url", ""),
            "creator": m.get("creator", ""), "license_id": m.get("license_id", ""),
            "immutable_source_id": f"{page_key(page) or 'local'}:{sha[:16]}", "acquisition_batch_id": batch,
            "sha256": sha, "notes": f"{batch}: agent review",
        })
    # notebook §2 invariant: a family never straddles eval and train
    splits: dict[str, set[str]] = defaultdict(set)
    for r in rows:
        splits[r["capture_family_id"]].add(r["split_hint"])
    dropped = [r["filename"] for r in rows if r["split_hint"] == "train_only"
               and splits[r["capture_family_id"]] == {"eval_ok", "train_only"}]
    rows = [r for r in rows if r["filename"] not in set(dropped)]
    copied = 0
    if labels is not None:
        for r in rows:
            src = (labels / r["filename"]).with_suffix(".txt")
            if src.exists():
                dst = (out / "labels" / r["filename"]).with_suffix(".txt")
                dst.parent.mkdir(parents=True, exist_ok=True)
                dst.write_text(src.read_text(encoding="utf-8"), encoding="utf-8")
                copied += 1
    _write_csv(out / "manifest.csv", rows, MANIFEST_COLUMNS)
    families: dict[str, set[str]] = defaultdict(set)
    for r in rows:
        if r["adjudication_status"] == "agreed" and r["stratum"] and not r["synthetic"]:
            families[r["stratum"]].add(r["capture_family_id"])
    summary = {"rows": len(rows), "rejected": sum(v["decision"] == "reject" for v in verdicts),
               "decisions": dict(Counter(r["adjudication_status"] for r in rows)),
               "stratum_families": {k: len(v) for k, v in families.items()},
               "dropped_train_only_siblings_of_eval_families": dropped, "label_files": copied}
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    return summary


# ── 6. Build the next revision ───────────────────────────────────────────────
def build_revision(prev: Path, batches: list[tuple[Path, Path, Path | None]], out: Path, *,
                   relabel: Path | None = None, version: str = "") -> dict[str, Any]:
    """``prev`` (a published tree with ``manifest.csv``) + relabels + batches ->
    ``out``. ``batches`` are (manifest, photo root, label root or None)."""
    if out.exists() and any(out.iterdir()):
        raise SystemExit(f"{out} is not empty")
    old = _read_csv(prev / "manifest.csv")
    cols = list(old[0].keys())
    for extra in ["provenance", "relabeled_from", *MANIFEST_COLUMNS]:
        if extra not in cols:
            cols.append(extra)
    patch = {r["old_filename"]: r for r in _read_csv(relabel)} if relabel else {}
    rows: list[dict[str, Any]] = []
    links: list[tuple[Path, Path]] = []
    for r in old:
        src = prev / r["filename"]
        p = patch.get(r["filename"])
        if p:
            r = {**r, "filename": p["new_filename"], "class": p["class"], "role": p.get("role") or "positive",
                 "hn_kind": p.get("hn_kind", ""), "split_hint": p.get("split_hint") or "train_only",
                 "relabeled_from": p.get("relabeled_from") or r.get("class", ""),
                 "notes": (p.get("note") or r.get("notes", ""))[:600]}
        rows.append(r)
        links.append((src, out / r["filename"]))
        label = src.with_suffix(".txt")
        if label.exists():
            links.append((label, (out / r["filename"]).with_suffix(".txt")))
    missing = set(patch) - {r["filename"] for r in old}
    if missing:
        raise SystemExit(f"relabel rows not in the previous manifest: {sorted(missing)[:5]}")
    taken = {r["filename"] for r in rows}
    per_batch: Counter[str] = Counter()
    for manifest, photos, labels in batches:
        for r in _read_csv(manifest):
            if r["filename"] in taken:
                raise SystemExit(f"filename clash: {r['filename']}")
            taken.add(r["filename"])
            r.setdefault("provenance", "")
            r["provenance"] = r["provenance"] or (f"new_{version}" if version else "new")
            rows.append(r)
            cols += [c for c in r if c not in cols]
            links.append((photos / r["filename"], out / r["filename"]))
            if labels is not None and (labels / r["filename"]).with_suffix(".txt").exists():
                links.append(((labels / r["filename"]).with_suffix(".txt"), (out / r["filename"]).with_suffix(".txt")))
            per_batch[manifest.parent.name or str(manifest)] += 1
    for src, dst in links:
        if not src.exists():
            raise SystemExit(f"missing source file {src}")
        dst.parent.mkdir(parents=True, exist_ok=True)
        if src.suffix == ".txt":
            dst.write_text(src.read_text(encoding="utf-8"), encoding="utf-8")
        else:
            try:
                os.link(src, dst)
            except OSError:  # another filesystem: copy
                dst.write_bytes(src.read_bytes())
    _write_csv(out / "manifest.csv", rows, cols)
    info = {"version": version, "rows": len(rows), "counts": dict(Counter(r["class"] for r in rows)),
            "split_hint": dict(Counter(r.get("split_hint", "") for r in rows)),
            "relabeled": len(patch), "new_rows_by_batch": dict(per_batch),
            "label_files": sum(1 for _, d in links if d.suffix == ".txt"),
            "boundary_rows": sum(1 for r in rows if r.get("hn_kind") == "boundary")}
    (out / "build_info.json").write_text(json.dumps(info, indent=1), encoding="utf-8")
    return info


# ── CLI ──────────────────────────────────────────────────────────────────────
def _files_arg(root: Path, screen_csv: Path | None, keep_list: Path | None, cls: str | None) -> list[str]:
    if keep_list is not None:
        return [x for x in keep_list.read_text(encoding="utf-8").split() if x]
    if screen_csv is not None:
        return [r["filename"] for r in _read_csv(screen_csv) if r.get("verdict", "keep") == "keep"]
    return sorted(p.relative_to(root).as_posix() for p in root.rglob("*")
                  if p.suffix.lower() in IMG_EXTS and (cls is None or p.relative_to(root).parts[0] == cls))


def _screen_main(args: argparse.Namespace) -> int:
    targets = {k: int(v) for k, v in (t.split("=", 1) for t in args.targets.split(",") if t)}
    rows = screen(
        args.root, meta=_read_meta(args.meta, args.where), meta_filters=bool(args.where),
        only_classes=set(args.only_classes.split(",")) if args.only_classes else None,
        against=args.against, bench=args.bench, sift=args.sift, workers=args.workers,
    )
    summary = summarise(rows, targets)
    write_outputs(rows, summary, args.out)
    if args.sheets:
        summary["contact_sheets"] = contact_sheets(args.root, rows, args.sheets)
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    if summary["verdicts"].get("drop:bench_leak"):
        print("STOP: photos duplicate the OOD benchmark; they must not enter the supplement", file=sys.stderr)
        return 2
    if summary["synthetic_share"] > SYNTHETIC_MAX_SHARE:
        print(f"STOP: {summary['synthetic_share']:.1%} of kept photos are AI-generated "
              f"(cap {SYNTHETIC_MAX_SHARE:.0%})", file=sys.stderr)
        return 3
    return 0


def _parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n\n")[0],
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)

    h = sub.add_parser("harvest", help="collect candidate photos")
    h.add_argument("source", choices=("se", "ddg"))
    h.add_argument("--out", type=Path, required=True)
    h.add_argument("--class", dest="cls", default="leaf_scorch_underwatering")
    h.add_argument("--query", action="append", default=[], help="replaces the built-in queries (repeatable)")
    h.add_argument("--skip-pages", type=Path, action="append", default=[],
                   help="manifest CSV or meta JSONL whose source pages are already used (repeatable)")
    h.add_argument("--per-query", type=int, default=40, help="ddg: results per query")

    s = sub.add_parser("screen", help="drop objective defects, bucket the rest")
    s.add_argument("--root", type=Path, required=True, help="folder holding <class>/<photo> (+ <photo>.txt boxes)")
    s.add_argument("--out", type=Path, required=True, help="output prefix (.csv + .json)")
    s.add_argument("--meta", type=Path, help="CSV keyed by filename: synthetic, capture_family_id, ...")
    s.add_argument("--where", action="append", default=[], help="keep only meta rows with COL=VALUE")
    s.add_argument("--only-classes", help="comma-separated class folders to screen")
    s.add_argument("--against", type=Path, action="append", default=[], help="reference corpus (repeatable)")
    s.add_argument("--bench", type=Path, help="OOD benchmark folder; a near-duplicate of it exits 2")
    s.add_argument("--sift", action="store_true", help="also match crops/re-encodes against --against (slow)")
    s.add_argument("--sheets", type=Path, help="write contact sheets per class and bucket here")
    s.add_argument("--targets", default=",".join(f"{k}={v}" for k, v in DEFAULT_TARGETS.items()),
                   help="families still needed, CLASS=N,...")
    s.add_argument("--workers", type=int, default=8)

    sh = sub.add_parser("sheets", help="numbered contact sheets + index.csv")
    sh.add_argument("--root", type=Path, required=True)
    sh.add_argument("--out", type=Path, required=True)
    sh.add_argument("--screen", type=Path, help="screen CSV: its keep rows")
    sh.add_argument("--keep", type=Path, help="file listing <class>/<file> to include")
    sh.add_argument("--class", dest="cls")
    sh.add_argument("--prefix", default="T")
    sh.add_argument("--per-sheet", type=int, default=4, choices=(4, 9))

    b = sub.add_parser("brief", help="print an agent brief")
    b.add_argument("name", choices=sorted(BRIEFS))
    b.add_argument("--dir", required=True)

    bx = sub.add_parser("boxes", help="leaf boxes: draft, edit, export")
    bx.add_argument("cmd", choices=("draft", "info", "show", "zoom", "add", "edit", "del", "clear", "done",
                                    "list", "export"))
    bx.add_argument("target", nargs="?", default="", help="photo id (editor) or share file (list)")
    bx.add_argument("values", nargs="*", help="coordinates, box numbers, or complete|unboxable + note")
    bx.add_argument("--work", type=Path, required=True)
    bx.add_argument("--root", type=Path, help="draft: photo root")
    bx.add_argument("--files", type=Path, help="draft: file listing <class>/<file>")
    bx.add_argument("--models", type=Path, help="draft: bundle folder holding detector.onnx")
    bx.add_argument("--prefix", default="p")
    bx.add_argument("--out", type=Path, help="export: label root")

    m = sub.add_parser("merge", help="review verdicts -> manifest rows")
    m.add_argument("--root", type=Path, required=True)
    m.add_argument("--verdicts", nargs="+", required=True)
    m.add_argument("--meta", nargs="*", default=[], help="harvest meta.jsonl and/or a collector's manifest CSV")
    m.add_argument("--labels", type=Path)
    m.add_argument("--batch", required=True, help="acquisition_batch_id, also salts family ids")
    m.add_argument("--out", type=Path, required=True)

    bd = sub.add_parser("build", help="previous revision + batches -> next revision tree")
    bd.add_argument("--prev", type=Path, required=True)
    bd.add_argument("--batch", action="append", required=True, help="MANIFEST:PHOTO_ROOT[:LABEL_ROOT]")
    bd.add_argument("--relabel", type=Path, help="CSV: old_filename,new_filename,class,role,hn_kind,...")
    bd.add_argument("--version", default="")
    bd.add_argument("--out", type=Path, required=True)
    return ap


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    if args.command == "screen":
        return _screen_main(args)
    if args.command == "harvest":
        skip = used_pages(args.skip_pages)
        args.out.mkdir(parents=True, exist_ok=True)
        if args.source == "se":
            n = harvest_se(args.out, args.cls, args.query or SE_QUERIES, skip)
        else:
            n = harvest_ddg(args.out, args.cls, args.query or DDG_QUERIES, skip, per_query=args.per_query)
        print(f"{n} photos saved under {args.out / args.cls}")
        return 0
    if args.command == "sheets":
        files = _files_arg(args.root, args.screen, args.keep, args.cls)
        n = make_sheets(args.root, files, args.out, prefix=args.prefix, per_sheet=args.per_sheet)
        print(f"{n} photos on {-(-n // args.per_sheet)} sheets in {args.out}")
        return 0
    if args.command == "brief":
        print(BRIEFS[args.name].format(dir=args.dir, tool=Path(__file__).resolve()))
        return 0
    if args.command == "boxes":
        if args.cmd == "draft":
            if not (args.root and args.models):
                raise SystemExit("boxes draft needs --root and --models")
            ids = boxes_draft(args.root, _files_arg(args.root, None, args.files, None), args.models, args.work,
                              prefix=args.prefix)
            print(f"{len(ids)} work files; shares in {args.work / 'shares'}")
        elif args.cmd == "export":
            if not args.out:
                raise SystemExit("boxes export needs --out")
            print(json.dumps(boxes_export(args.work, args.out)))
        else:
            print(boxes_command(args.work, args.cmd, args.target, args.values))
        return 0
    if args.command == "merge":
        metas: list[dict[str, Any]] = []
        for p in _expand(args.meta):
            metas += _read_jsonl([p]) if p.suffix == ".jsonl" else _read_csv(p)
        summary = merge_round(args.root, _read_jsonl(_expand(args.verdicts)), metas, labels=args.labels,
                              batch=args.batch, out=args.out)
        print(json.dumps(summary, indent=2))
        return 0
    if args.command == "build":
        batches = []
        for spec in args.batch:
            parts = spec.split(":")
            if len(parts) not in (2, 3):
                raise SystemExit(f"--batch {spec!r}: expected MANIFEST:PHOTO_ROOT[:LABEL_ROOT]")
            batches.append((Path(parts[0]), Path(parts[1]), Path(parts[2]) if len(parts) == 3 else None))
        info = build_revision(args.prev, batches, args.out, relabel=args.relabel, version=args.version)
        print(json.dumps(info, indent=1))
        print("next: python filter_supplement.py --root OUT --bench BENCH --out REPORT; publish "
              "REPORT.csv as OUT/manifest.csv")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
