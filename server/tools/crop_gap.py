#!/usr/bin/env python3
"""crop_gap: why does the served crop vote score below the whole image alone?

ROADMAP P3 "Crop-vs-whole gap". §6 of the notebook measured, on 2.7.5's
``val_realworld``, end-to-end ``served_vote`` disease macro-F1 0.824 against
0.865 for the classifier on the whole image, with ``nutrient_deficiency``
losing most. That comparison mixes several things: the served pass decodes the
photo at the app's 1024 px upload size, the whole frame is scored inside the
same INT8 batch as the crops (dynamic quantisation is per tensor across the
batch), the crops are mean-voted with the frame, and the blur / OOD gates turn
some answers into abstentions. This tool records each of those separately for
one bundle on one eval tree, so the gap can be split by cause before anyone
treats segmentation as the fix.

Three subcommands::

    # Sweep extra crop context x voting with per-image resume and held-out selection
    python tools/crop_gap.py sweep --bundle models/ --eval-dir SUPP --manifest MANIFEST \
        --split-hint eval_ok --eval-through-version 2.7.5 --cache cache \
        --md sweep.md --out sweep.json


    # 1. record: one pass per photo through the SERVING code, rows -> JSON
    python tools/crop_gap.py record --bundle models/ --eval-dir SUPP \\
        --manifest SUPP/manifest.csv --split-hint eval_ok \\
        --eval-through-version 2.7.5 --workers 16 --threads 2 --out rows.json

    # 2. report: the gap split by cause, per class, family-bootstrap intervals,
    #    and alternative vote rules simulated from the recorded members
    python tools/crop_gap.py report rows.json --md report.md --out report.json

What ``record`` keeps per photo: the whole-image prediction on the original
file and on the upload-sized frame (each scored alone), every crop's box (area
fraction, aspect, detector confidence, crop pixels, upscale factor to the
classifier's resize) with its raw probabilities, the whole frame as scored in
the crop batch, the served verdict and abstention reason from
``PlantDiseasePipeline.analyze`` itself, and the capture family. The served
verdict is produced by the real pipeline with the recorded detector and
classifier outputs injected, so the served path and the recorded members are
the same forward pass, not two passes that could drift.

Row eligibility reuses ``paired_eval``'s manifest join and provenance filter
(``_manifest_provenance``, ``_manifest_capture_families``,
``collect_eval_items``): pass ``--eval-through-version`` with the bundle's own
version to keep only rows it never trained on.

Simulated vote rules in ``report`` are chosen on the scored slice. They are
hypotheses for a held-out check, never results.

Offline tool: never imported by the server. ``report`` needs only numpy.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import sys
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

_SERVER_DIR = Path(__file__).resolve().parent.parent
if str(_SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(_SERVER_DIR))

SCHEMA = "crop_gap/v1"
DEFAULT_UPLOAD_MAX_SIDE = 1024      # notebook §6 SERVED_UPLOAD_MAX_SIDE (app upload)
NON_DISEASE = ("healthy", "not_a_plant")
ABSTAIN = -1

# Cause thresholds (report defaults; each is a CLI flag).
SMALL_AREA = 0.05        # box area fraction under which a crop counts as small
LOW_CONF = 0.40          # = pipeline.NAP_DETECTOR_CONF_FLOOR
LOWRES_UPSCALE = 1.5     # crop short side upscaled more than this to reach the resize

_EXIF_TRANSPOSE = {2: "FLIP_LEFT_RIGHT", 3: "ROTATE_180", 4: "FLIP_TOP_BOTTOM",
                   5: "TRANSPOSE", 6: "ROTATE_270", 7: "TRANSVERSE", 8: "ROTATE_90"}


# ── recording ────────────────────────────────────────────────────────────────

def load_photo(path: Path, max_side: int | None):
    """``(original, upload, orientation)``, both RGB and EXIF-upright.

    ``upload`` is the frame the server receives from the app: long side at most
    ``max_side``, JPEG draft then bilinear, floor-rounded (the notebook's
    ``_served_load``). The server applies ``exif_transpose`` before the
    pipeline, so both images are turned upright here too.
    """
    from PIL import Image

    def upright(im, orientation):
        name = _EXIF_TRANSPOSE.get(orientation)
        return im.transpose(getattr(Image.Transpose, name)) if name else im

    with Image.open(path) as im:
        orientation = int(im.getexif().get(0x0112, 1) or 1)
        original = upright(im.convert("RGB"), orientation)
    w, h = original.size
    if not max_side or max(w, h) <= max_side:
        return original, original, orientation
    with Image.open(path) as im:
        r = max_side / max(im.size)
        tw, th = max(1, int(im.size[0] * r)), max(1, int(im.size[1] * r))
        if im.format == "JPEG":
            im.draft("RGB", (tw, th))
        small = im.convert("RGB")
        if small.size != (tw, th):
            small = small.resize((tw, th), Image.BILINEAR)
    return original, upright(small, orientation), orientation


def _probs_list(result: dict, class_names: list[str]) -> list[float]:
    probs = result["all_probs"]
    return [round(float(probs[c]), 7) for c in class_names]


def served_with_recorded(pipe, img, stage1: dict, batch: list, batch_results: list,
                         whole_alone: dict) -> dict:
    """Run the real ``pipe.analyze(img)`` on already-computed model outputs.

    The detector and classifier calls inside ``analyze`` are answered from the
    recorded results, so the verdict comes from production postprocessing,
    voting and gates over exactly the members this tool records. A call that
    does not match what was recorded (different crops, a second batch) raises:
    the replay must never silently diverge from the serving path.
    """
    det, clf = pipe.detector, pipe.classifier
    sizes = [m.size for m in batch]

    def detect(im):
        if im is not img:
            raise RuntimeError("analyze ran the detector on an unexpected image")
        return stage1

    def classify_batch(imgs):
        if [m.size for m in imgs] != sizes:
            raise RuntimeError(
                f"served batch {[m.size for m in imgs]} differs from recorded {sizes}")
        return batch_results

    def classify(im):
        if im.size != img.size:
            raise RuntimeError("analyze classified an unexpected single image")
        return whole_alone

    det.detect, clf.classify_batch, clf.classify = detect, classify_batch, classify
    try:
        return pipe.analyze(img)
    finally:
        for obj, name in ((det, "detect"), (clf, "classify_batch"), (clf, "classify")):
            obj.__dict__.pop(name, None)


def record_photo(pipe, path: Path, upload_max_side: int | None) -> dict:
    """One photo -> one recorded row (without label / family, added by the caller)."""
    import pipeline as pl
    from tools.paired_eval import _served_verdict

    clf = pipe.classifier
    names = list(clf.CLASS_NAMES)
    original, img, orientation = load_photo(path, upload_max_side)
    whole_alone = clf.classify(img)
    whole_orig = clf.classify(original) if original.size != img.size else None
    focus = float(pl._variance_of_laplacian(img))
    stage1 = pipe.detector.detect(img)
    detections = stage1["detections"]
    resize_target = int(round(clf.img_size * clf.eval_resize_ratio))
    W, H = img.size
    members: list[dict] = []
    batch: list = []
    batch_results: list = []
    n_sized = 0
    size_fallback = False
    ood = getattr(pipe, "embedding_ood", None)

    def ood_score(res):
        emb = res.get("embedding")
        if ood is None or emb is None:
            return None
        s = float(ood.score(emb))
        return s if s == s else None

    if detections:
        sized_ok = [d for d in detections
                    if int(d.get("width", 0)) >= pl.MIN_CROP_SIZE
                    and int(d.get("height", 0)) >= pl.MIN_CROP_SIZE
                    and int(d.get("width", 0)) * int(d.get("height", 0)) / max(W * H, 1)
                    >= pl.MIN_BBOX_AREA_FRAC]
        n_sized = len(sized_ok)
        size_fallback = not sized_ok
        sized = pipe._size_filter(detections, img.size)
        ranked = sorted(sized, key=lambda d: -d["confidence"])[: pipe._MAX_RECLASSIFY]
        crops = [pipe._extract_crop(img, box, pipe.context_margin) for box in ranked]
        batch = crops + ([img] if pl.FOLD_WHOLE_FRAME_VOTE else [])
        batch_results = clf.classify_batch(batch)
        for box, crop, res in zip(ranked, crops, batch_results, strict=False):
            bw, bh = int(box.get("width", 0)), int(box.get("height", 0))
            members.append({
                "kind": "crop",
                "box": [int(box.get("x", 0)), int(box.get("y", 0)), bw, bh],
                "det_conf": round(float(box["confidence"]), 5),
                "area_frac": round(bw * bh / max(W * H, 1), 6),
                "aspect": round(max(bw, bh) / max(min(bw, bh), 1), 4),
                "crop_wh": list(crop.size),
                "upscale": round(resize_target / max(min(crop.size), 1), 4),
                "probs": _probs_list(res, names),
                "ood": ood_score(res),
            })
        if pl.FOLD_WHOLE_FRAME_VOTE:
            res = batch_results[len(crops)]
            members.append({"kind": "whole", "batched": True,
                            "probs": _probs_list(res, names), "ood": ood_score(res)})
    else:
        members.append({"kind": "whole", "batched": False,
                        "probs": _probs_list(whole_alone, names), "ood": ood_score(whole_alone)})
    served = served_with_recorded(pipe, img, stage1, batch, batch_results, whole_alone)
    scored, reason = _served_verdict(served)
    return {
        "image": {"orig_wh": list(original.size), "wh": [W, H],
                  "exif_orientation": orientation, "focus": round(focus, 3)},
        "det_conf": round(float(stage1.get("confidence", 0.0)), 5),
        "n_detections": len(detections),
        "n_sized": n_sized,
        "size_fallback": size_fallback,
        "whole_alone": _probs_list(whole_alone, names),
        "whole_orig": _probs_list(whole_orig, names) if whole_orig is not None else None,
        "members": members,
        "served": {"class_name": served.get("class_name"),
                   "confidence": float(served.get("confidence") or 0.0),
                   "abstained": bool(served.get("abstained")),
                   "abstention_reason": served.get("abstention_reason"),
                   "scored": scored, "reason": reason},
    }


_WORKER: dict = {}


def _worker_init(bundle: str, server_dir: str) -> None:
    if server_dir not in sys.path:
        sys.path.insert(0, server_dir)
    from pipeline import PlantDiseasePipeline
    from tools.paired_eval import _bundle_entry

    root = Path(bundle)
    _WORKER["pipe"] = PlantDiseasePipeline(
        root / "detector.onnx", _bundle_entry(root), require_bundle_manifest=True)


def _worker_record(job: tuple[str, int | None]) -> dict:
    path, side = job
    return record_photo(_WORKER["pipe"], Path(path), side)


def _select_rows(args):
    os.environ["ONNX_INTRA_OP_THREADS"] = str(args.threads)
    from classifier import DiseaseClassifier
    from tools.paired_eval import (
        _load_bundle_binding,
        _manifest_capture_families,
        _manifest_provenance,
        _stratified_limit,
        collect_eval_items,
    )

    binding = _load_bundle_binding(args.bundle)
    clf = DiseaseClassifier(binding["classifier_path"], exact_model_path=True)
    names = list(clf.CLASS_NAMES)
    prov_filter = {p.strip() for p in args.provenance.split(",") if p.strip()}
    prov_by_stem = None
    if prov_filter:
        if not (args.manifest and args.eval_through_version):
            raise SystemExit("--provenance needs --manifest and --eval-through-version "
                             "(pass --provenance '' for a tree that is held out by "
                             "construction, e.g. a run's own holdout)")
        prov_by_stem = _manifest_provenance(args.manifest, args.split_hint,
                                            args.eval_through_version)
    families = (_manifest_capture_families(args.manifest, args.split_hint)
                if args.manifest else None)
    paths, y_true, stats = collect_eval_items(args.eval_dir, names, prov_filter or None,
                                              prov_by_stem, families)
    groups = stats["group_ids"]
    if args.limit:
        keep = set(map(str, _stratified_limit(paths, y_true, args.limit)[0]))
        sel = [i for i, p in enumerate(paths) if str(p) in keep]
        paths, y_true, groups = ([paths[i] for i in sel], [y_true[i] for i in sel],
                                 [groups[i] for i in sel])
    if not paths:
        raise SystemExit("no rows survived the filter")
    missing = sum(g is None for g in groups)
    print(f"rows: {len(paths)} of {stats['seen']} seen; by class "
          f"{dict(Counter(names[y] for y in y_true))}; rows without family {missing}",
          flush=True)
    return binding, names, paths, y_true, groups, stats


def _run_jobs(args, worker, jobs):
    if args.workers <= 1:
        yield from map(worker, jobs)
    else:
        import multiprocessing as mp

        with ProcessPoolExecutor(args.workers, mp_context=mp.get_context("spawn"),
                                 initializer=_worker_init,
                                 initargs=(str(args.bundle), str(_SERVER_DIR))) as ex:
            yield from ex.map(worker, jobs, chunksize=4)


def cmd_record(args) -> None:
    binding, names, paths, y_true, groups, stats = _select_rows(args)
    missing = sum(g is None for g in groups)
    side = args.upload_max_side or None
    jobs = [(str(p), side) for p in paths]
    t0 = time.time()
    rows: list[dict] = []
    _worker_init(str(args.bundle), str(_SERVER_DIR))   # also the run's T and crop cap
    pipe = _WORKER["pipe"]
    clf = pipe.classifier
    for i, rec in enumerate(_run_jobs(args, _worker_record, jobs)):
        rec["item"] = paths[i].relative_to(args.eval_dir).as_posix()
        rec["y"] = names[y_true[i]]
        rec["group"] = groups[i] if groups[i] is not None else f"row:{rec['item']}"
        rec["group_from_manifest"] = groups[i] is not None
        rows.append(rec)
        if (i + 1) % 200 == 0 or i + 1 == len(jobs):
            print(f"  {i + 1}/{len(jobs)}  ({(i + 1) / max(time.time() - t0, 1e-6):.1f}/s)",
                  flush=True)
    import pipeline as pl

    payload = {
        "schema": SCHEMA,
        "bundle": {k: v for k, v in binding.items() if k != "classifier_path"},
        "class_names": names,
        "temperature": float(pipe.temperature),
        "upload_max_side": side,
        "fold_whole_frame_vote": bool(pl.FOLD_WHOLE_FRAME_VOTE),
        "max_crops": int(pipe._MAX_RECLASSIFY),
        "resize_target": int(round(clf.img_size * clf.eval_resize_ratio)),
        "selection": {"eval_dir": str(args.eval_dir), "manifest": str(args.manifest or ""),
                      "split_hint": args.split_hint, "provenance": args.provenance,
                      "eval_through_version": args.eval_through_version,
                      "limit": args.limit, "seen": stats["seen"],
                      "dropped_not_supplement": stats["dropped_not_supplement"],
                      "dropped_provenance": stats["dropped_provenance"],
                      "rows_without_family": missing},
        "rows": rows,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(payload), encoding="utf-8")
    print(f"wrote {args.out} ({len(rows)} rows, {time.time() - t0:.0f}s)")


# ── paired geometry x vote sweep (S3, before gates) ────────────────────────────

def sweep_grid(pipe, margins):
    from bundle import Vote, context_margin

    # Put the verified bundle first even when evaluating a future weighted bundle.
    grid = [(pipe.context_margin, pipe.vote)]
    for margin in margins:
        margin = context_margin({"context_margin": margin})
        for vote in (Vote(), Vote("area_weighted_mean", 1.0), Vote("frame_weighted_mean", 3.0)):
            if (margin, vote) not in grid:
                grid.append((margin, vote))
    return grid


def sweep_photo(pipe, img, grid):
    """One detection. Rebatch the frame for every margin (dynamic INT8 scales)."""
    import pipeline as pl

    if not pl.FOLD_WHOLE_FRAME_VOTE:
        raise ValueError("the sweep needs the whole-frame member")
    clf = pipe.classifier
    names = clf.CLASS_NAMES
    boxes = pipe.detector.detect(img)["detections"]
    if not boxes:
        p = pl._apply_temperature(clf.classify(img)["all_probs"], pipe.temperature)
        return [[p[k] for k in names]] * len(grid)
    ranked = sorted(pipe._size_filter(boxes, img.size),
                    key=lambda box: -box["confidence"])[:pipe._MAX_RECLASSIFY]
    batches = {}
    predictions = []
    for margin, vote in grid:
        if margin not in batches:
            crops = [pipe._extract_crop(img, box, margin) for box in ranked]
            results = clf.classify_batch([*crops, img])
            batches[margin] = [pl._apply_temperature(r["all_probs"], pipe.temperature)
                               for r in results]
        members = batches[margin]
        if vote.rule == "equal_mean_probabilities":
            p = pl._fold_votes(members, names)
        else:
            p = pl._weighted_vote(members, names, ranked, img.size, vote)
        predictions.append([p[k] for k in names])
    return predictions


def _worker_sweep(job):
    path, side, grid, cache = job
    # Predictions only. Rejoin labels and family IDs from this run's manifest.
    key = hashlib.sha256(Path(path).read_bytes()).hexdigest()
    dest = cache / f"{key}.json"
    if dest.exists():
        return json.loads(dest.read_text()), True
    _, img, _ = load_photo(Path(path), side)
    scores = sweep_photo(_WORKER["pipe"], img, grid)
    tmp = dest.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(scores, allow_nan=False))
    tmp.replace(dest)
    return scores, False


def _interval(values):
    draws = values[1:][np.isfinite(values[1:])]
    if not np.isfinite(values[0]):
        return None
    limits = list(np.percentile(draws, (2.5, 97.5))) if len(draws) else [None, None]
    return [float(values[0]), *limits]


def sweep_report(rows, votes, boot):
    from tools import vote_cv

    fixed, cv, picks, seed_acc = vote_cv.cross_validate(rows, votes, {}, boot, joint_only=True)
    metrics = ["accuracy", "macro_f1", "disease5", "fire", "strong",
               *[k for k in fixed if k.startswith(("to healthy ", "R ", "P "))]]
    table = {}
    for key in metrics:
        base = fixed[key][:, 0]
        series = {name: fixed[key][:, i] for i, name in enumerate(votes)}
        series["CV selected"] = cv["joint"][key][:, 0]
        table[key] = {name: {"estimate": _interval(x), "delta": _interval(x - base)}
                      for name, x in series.items()}
    return {
        "n_rows": rows.n, "n_families": boot.n_families,
        "support": {name: int((rows.y == i).sum()) for i, name in enumerate(rows.names)},
        "default": next(iter(votes)), "fold_seeds": vote_cv.SEEDS,
        "fold_picks": picks["joint"], "seed_accuracy": seed_acc, "metrics": table,
    }


def sweep_markdown(rep):
    def fmt(x, signed=False):
        if x is None:
            return "n/a"
        fmt_spec = "+.2f" if signed else ".2f"
        point, lo, hi = ["n/a" if v is None else format(100 * v, fmt_spec) for v in x]
        return f"{point} [{lo}, {hi}]"

    lines = [
        f"# Crop sweep {rep['bundle']['model_version']} ({rep['bundle']['bundle_id']})",
        "", f"{rep['n_rows']} rows, {rep['n_families']} capture families. "
        f"Upload limit {rep['upload_max_side']} px. Baseline {rep['default']}.",
        f"Class counts {rep['support']}. Selection {rep['selection']}.",
        "", "S3 before gates, with existing temperature. Diagnostic only. "
        "Fixed grid comparisons are exploratory. Each margin adds to the existing 10% padding per side.",
        f"Estimates in %, paired changes in pp. 95% percentile intervals over {rep['boot']} "
        f"capture-family draws (seed {rep['seed']}). Undefined ratios omitted.",
        "Macro-F1 averages all classes with true support in each draw. disease5 uses the five "
        "common diseases. R and P denote recall and precision. fire counts disease calls among "
        "healthy rows, strong requires probability >=0.65. To healthy is conditional on true class.",
        "", "CV pools held-out counts over five family folds for each of five seeds. "
        "Selection repeats within every bootstrap draw. Training folds must preserve healthy "
        "recall and precision and avoid increases in fire and strong versus default, then "
        "maximize accuracy, disease5 and finally prefer earlier grid entries.",
        f"Fold choices {dict(Counter(rep['fold_picks']))}.",
    ]
    for key, scores in rep["metrics"].items():
        lines.extend(["", f"## {key}", "", "| Extra margin / vote / frame weight | Estimate | Δ vs default |",
                      "|---|---:|---:|"])
        for name, score in scores.items():
            lines.append(f"| {name} | {fmt(score['estimate'])} | {fmt(score['delta'], True)} |")
    return "\n".join(lines) + "\n"


def cmd_sweep(args):
    from types import SimpleNamespace

    import onnxruntime
    import PIL

    binding, names, paths, y, groups, stats = _select_rows(args)
    if not all(groups) or len(set(groups)) < 5:
        raise SystemExit("sweep requires complete manifest groups and at least five families")
    if args.expected_rows and len(paths) != args.expected_rows:
        raise SystemExit(f"expected {args.expected_rows} rows, found {len(paths)}")
    if args.eval_through_version and args.eval_through_version != binding["model_version"]:
        raise SystemExit("use the evaluated bundle's own version for the provenance cutoff")
    if args.boot < 1 or args.workers < 1 or args.threads < 1:
        raise SystemExit("boot, workers and threads must be positive")
    _worker_init(str(args.bundle), str(_SERVER_DIR))
    pipe = _WORKER["pipe"]
    grid = sweep_grid(pipe, args.margins)
    labels = [f"{m} / {v.rule} / {v.frame_weight}" for m, v in grid]
    side = args.upload_max_side or None
    meta = {
        "bundle": {k: v for k, v in binding.items() if k != "classifier_path"},
        "grid": labels, "upload_max_side": side, "temperature": float(pipe.temperature),
        "onnxruntime": onnxruntime.__version__, "pillow": PIL.__version__, "numpy": np.__version__,
        "threads": args.threads,
        "code": {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                 for p in (Path(__file__), *(_SERVER_DIR / f"{mod}.py"
                           for mod in ("pipeline", "classifier", "detector", "bundle")))},
    }
    cache = args.cache / hashlib.sha256(json.dumps(meta, sort_keys=True).encode()).hexdigest()
    cache.mkdir(parents=True, exist_ok=True)
    jobs = [(str(p), side, grid, cache) for p in paths]
    t0 = time.monotonic()
    predictions, hits = [], 0
    for i, (scores, hit) in enumerate(_run_jobs(args, _worker_sweep, jobs), 1):
        predictions.append(scores)
        hits += hit
        if i % 50 == 0 or i == len(paths):
            print(f"{i}/{len(paths)} ({hits} cached, {time.monotonic()-t0:.1f}s)", flush=True)
    matrix = np.asarray(predictions, dtype=float)
    if matrix.shape != (len(paths), len(grid), len(names)) or not np.isfinite(matrix).all():
        raise ValueError("invalid sweep predictions")
    votes = {name: matrix[:, i] for i, name in enumerate(labels)}
    rows = SimpleNamespace(n=len(paths), names=names, y=np.asarray(y), groups=np.asarray(groups))
    rep = sweep_report(rows, votes, Boot(rows.groups, args.boot, args.seed))
    rep.update(meta, boot=args.boot, seed=args.seed, selection={
        "eval_dir": str(args.eval_dir), "seen": stats["seen"], "limit": args.limit,
        "manifest_sha256": hashlib.sha256(args.manifest.read_bytes()).hexdigest(),
        "split_hint": args.split_hint, "provenance": args.provenance,
        "eval_through_version": args.eval_through_version,
    })
    for path in (args.out, args.md):
        path.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(rep, indent=2, allow_nan=False))
    args.md.write_text(sweep_markdown(rep))
    print(f"Wrote {args.md} and {args.out}")


def derive_manifest(rows: list[dict], stamped: list[dict]) -> tuple[list[dict], Counter]:
    """Fill what a published manifest leaves blank, from one run's own record.

    A supplement revision published before a run's stamps were folded in (v9
    carries no ``2.7.5``) leaves ``first_seen_model_version`` blank on legacy
    rows, which ``paired_eval``'s filter cannot read. The run's
    ``analysis/supplement_manifest_next.csv`` is the record of what it trained:

    * blank here, stamped there -> that version (the run trained on it);
    * blank here, listed there unstamped -> ``never`` (the run held it out);
    * blank here, absent there -> ``never`` (the run never had the photo);
    * a value here is kept.

    A blank ``capture_family_id`` becomes ``solo:<filename>``: the notebook
    makes such a row its own group, and the bootstrap needs a family per row.
    ``first_seen_source`` records which rule decided each row.
    """
    by_file = {(r.get("filename") or "").strip(): r for r in stamped}
    out, tally = [], Counter()
    for r in rows:
        r = dict(r)
        fn = (r.get("filename") or "").strip()
        fs = (r.get("first_seen_model_version") or "").strip()
        if fs:
            src = "published"
        elif fn in by_file:
            stamp = (by_file[fn].get("first_seen_model_version") or "").strip()
            fs, src = (stamp, "run_stamp") if stamp else ("never", "run_held_out")
        else:
            fs, src = "never", "absent_from_run"
        r["first_seen_model_version"] = fs
        r["first_seen_source"] = src
        if not (r.get("capture_family_id") or "").strip():
            r["capture_family_id"] = f"solo:{fn}"
        tally[src] += 1
        out.append(r)
    return out, tally


def cmd_derive_manifest(args) -> None:
    import csv

    def read(p):
        with open(p, newline="", encoding="utf-8") as f:
            return list(csv.DictReader(f))

    rows = read(args.manifest)
    out, tally = derive_manifest(rows, read(args.run_manifest))
    cols = list(rows[0].keys()) + [c for c in ("capture_family_id", "first_seen_model_version",
                                               "first_seen_source") if c not in rows[0]]
    with open(args.out, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=cols)
        w.writeheader()
        w.writerows(out)
    print(f"wrote {args.out}: {len(out)} rows; first_seen decided by {dict(tally)}")


# ── analysis ─────────────────────────────────────────────────────────────────

def calibrate(p: np.ndarray, T: float) -> np.ndarray:
    """``pipeline._apply_temperature`` on an array of probability rows."""
    p = np.asarray(p, dtype=np.float64)
    if abs(T - 1.0) < 1e-6:
        return p
    q = np.maximum(p, 1e-12) ** (1.0 / T)
    return q / q.sum(axis=-1, keepdims=True)


class Rows:
    """Recorded rows as arrays, with the served instruments derived once."""

    def __init__(self, payload: dict):
        if payload.get("schema") != SCHEMA:
            raise SystemExit(f"not a {SCHEMA} file")
        self.meta = payload
        self.names: list[str] = list(payload["class_names"])
        self.T = float(payload["temperature"])
        rows = payload["rows"]
        self.rows = rows
        idx = {n: i for i, n in enumerate(self.names)}
        self.n = len(rows)
        self.y = np.array([idx[r["y"]] for r in rows], dtype=np.int64)
        self.groups = np.array([str(r["group"]) for r in rows], dtype=object)
        self.crops: list[dict] = []          # per row: arrays for the crop members
        whole_m, whole_a, whole_o = [], [], []
        for r in rows:
            cm = [m for m in r["members"] if m["kind"] == "crop"]
            wm = [m for m in r["members"] if m["kind"] == "whole"]
            whole_a.append(r["whole_alone"])
            whole_o.append(r["whole_orig"] if r["whole_orig"] is not None else r["whole_alone"])
            # Fold off: the vote is the crops alone; keep the alone frame as reference.
            whole_m.append(wm[0]["probs"] if wm else r["whole_alone"])
            self.crops.append({
                "p": calibrate(np.array([m["probs"] for m in cm], dtype=np.float64)
                               .reshape(-1, len(self.names)), self.T),
                "conf": np.array([m["det_conf"] for m in cm], dtype=np.float64),
                "area": np.array([m["area_frac"] for m in cm], dtype=np.float64),
                "upscale": np.array([m["upscale"] for m in cm], dtype=np.float64),
                "aspect": np.array([m["aspect"] for m in cm], dtype=np.float64),
            })
        self.has_whole_member = np.array(
            [any(m["kind"] == "whole" for m in r["members"]) for r in rows])
        self.whole_member = calibrate(np.array(whole_m), self.T)
        self.whole_alone = calibrate(np.array(whole_a), self.T)
        self.whole_orig = calibrate(np.array(whole_o), self.T)
        self.n_crops = np.array([len(c["conf"]) for c in self.crops], dtype=np.int64)
        self.no_box = np.array([r["n_detections"] == 0 for r in rows])
        reasons = [r["served"]["reason"] for r in rows]
        self.reason = np.array([x or "" for x in reasons], dtype=object)
        self.served = np.array([idx.get(r["served"]["scored"], ABSTAIN) for r in rows],
                               dtype=np.int64)

    def vote(self, rule) -> np.ndarray:
        """Argmax of ``rule(crops, whole)`` per row; no-box rows keep the frame."""
        out = np.empty(self.n, dtype=np.int64)
        for i in range(self.n):
            c = self.crops[i]
            w = self.whole_member[i] if self.has_whole_member[i] else None
            if len(c["conf"]) == 0:
                out[i] = int(np.argmax(self.whole_member[i]))
                continue
            out[i] = int(np.argmax(rule(c, w)))
        return out


def _mean_rule(crop_mask=None, whole_weight: float | str = 1.0, crop_weight=None):
    """Weighted mean of calibrated members. ``whole_weight='n'`` = 50/50 split."""
    def rule(c, w):
        keep = np.ones(len(c["conf"]), bool) if crop_mask is None else crop_mask(c)
        cw = np.ones(len(c["conf"])) if crop_weight is None else crop_weight(c)
        cw = np.where(keep, cw, 0.0)
        members, weights = [c["p"]], [cw]
        if w is not None:
            ww = float(max(keep.sum(), 1)) if whole_weight == "n" else float(whole_weight)
            members.append(w[None, :])
            weights.append(np.array([ww]))
        P = np.concatenate(members)
        Wt = np.concatenate(weights)
        if Wt.sum() <= 0:
            return w if w is not None else c["p"].mean(axis=0)
        return (P * Wt[:, None]).sum(axis=0) / Wt.sum()
    return rule


def _topk(key: str, k: int):
    def mask(c):
        order = np.argsort(-c[key], kind="stable")[:k]
        m = np.zeros(len(c[key]), bool)
        m[order] = True
        return m
    return mask


def _frame_if_disagree(c, w):
    if w is None:
        return c["p"].mean(axis=0)
    if int(np.argmax(c["p"].mean(axis=0))) != int(np.argmax(w)):
        return w
    return (c["p"].sum(axis=0) + w) / (len(c["conf"]) + 1)


def _geo_mean(c, w):
    P = c["p"] if w is None else np.concatenate([c["p"], w[None, :]])
    return np.log(np.maximum(P, 1e-12)).mean(axis=0)


def _max_conf_member(c, w):
    P = c["p"] if w is None else np.concatenate([c["p"], w[None, :]])
    return P[int(np.argmax(P.max(axis=1)))]


def vote_rules() -> dict:
    """Alternative vote rules, all computable from the recorded members."""
    return {
        "current (equal mean, frame weight 1)": _mean_rule(),
        "frame only (batched member)": lambda c, w: w if w is not None else c["p"][0],
        "frame weight 2": _mean_rule(whole_weight=2.0),
        "frame weight 3": _mean_rule(whole_weight=3.0),
        "frame = half the vote": _mean_rule(whole_weight="n"),
        "top-1 crop by conf + frame": _mean_rule(_topk("conf", 1)),
        "top-2 crops by conf + frame": _mean_rule(_topk("conf", 2)),
        "top-1 crop by area + frame": _mean_rule(_topk("area", 1)),
        "top-2 crops by area + frame": _mean_rule(_topk("area", 2)),
        "crops area>=0.02 + frame": _mean_rule(lambda c: c["area"] >= 0.02),
        "crops area>=0.05 + frame": _mean_rule(lambda c: c["area"] >= 0.05),
        "crops area>=0.10 + frame": _mean_rule(lambda c: c["area"] >= 0.10),
        "crops conf>=0.40 + frame": _mean_rule(lambda c: c["conf"] >= 0.40),
        "crops conf>=0.60 + frame": _mean_rule(lambda c: c["conf"] >= 0.60),
        "crops upscale<=1.5 + frame": _mean_rule(lambda c: c["upscale"] <= 1.5),
        "det-conf weighted crops + frame": _mean_rule(crop_weight=lambda c: c["conf"]),
        "area weighted crops + frame (frame area 1)": _mean_rule(
            crop_weight=lambda c: c["area"]),
        "frame when crops disagree": _frame_if_disagree,
        "geometric mean": _geo_mean,
        "most confident member": _max_conf_member,
        "top-1 crop alone (pre-2.7.5)": lambda c, w: c["p"][int(np.argmax(c["conf"]))],
    }


# ── family bootstrap ─────────────────────────────────────────────────────────

class Boot:
    """Family-resampling weights: ``W[b, i]`` = times row i's family was drawn."""

    def __init__(self, groups: np.ndarray, n_boot: int, seed: int = 0):
        fam, inv = np.unique(groups.astype(str), return_inverse=True)
        self.n_families = len(fam)
        rng = np.random.default_rng(seed)
        draws = rng.integers(0, len(fam), size=(n_boot, len(fam)))
        counts = np.stack([np.bincount(d, minlength=len(fam)) for d in draws])
        self.W = counts[:, inv].astype(np.float64)
        self.inv = inv

    def take(self, rows: np.ndarray) -> Boot:
        """The same replicates over derived units (e.g. crops) of ``rows``:
        each unit inherits its photo's family weight, so crops of one photo
        never count as independent."""
        sub = Boot.__new__(Boot)
        sub.W, sub.inv, sub.n_families = self.W[:, rows], self.inv[rows], self.n_families
        return sub

    def families(self, mask: np.ndarray) -> int:
        return int(len(np.unique(self.inv[mask])))

    def rate(self, ind: np.ndarray, mask: np.ndarray | None = None):
        """Point and CI of mean(ind) over ``mask`` rows (ind may be signed)."""
        mask = np.ones(len(ind), bool) if mask is None else mask
        if not mask.any():
            return (math.nan, math.nan, math.nan)
        ind = ind.astype(np.float64)
        point = float(ind[mask].mean())
        den = self.W @ mask.astype(np.float64)
        num = self.W @ (ind * mask)
        with np.errstate(invalid="ignore", divide="ignore"):
            reps = num / den
        reps = reps[np.isfinite(reps)]
        lo, hi = np.percentile(reps, [2.5, 97.5]) if reps.size else (math.nan, math.nan)
        return (point, float(lo), float(hi))

    def macro_f1(self, y: np.ndarray, p: np.ndarray, names: list[str],
                 p_ref: np.ndarray | None = None):
        """Disease macro-F1 over the disease classes present (eval_bootstrap's
        definition); with ``p_ref`` the paired difference ``F1(p) - F1(p_ref)``."""
        dis = [i for i, n in enumerate(names) if n not in NON_DISEASE]

        def f1(weights, pred):
            tp = np.stack([weights @ ((y == d) & (pred == d)) for d in dis], -1)
            fp = np.stack([weights @ ((y != d) & (pred == d)) for d in dis], -1)
            fn = np.stack([weights @ ((y == d) & (pred != d)) for d in dis], -1)
            sup = np.stack([weights @ (y == d) for d in dis], -1)
            den = 2 * tp + fp + fn
            with np.errstate(invalid="ignore", divide="ignore"):
                f = np.where(den > 0, 2 * tp / np.where(den > 0, den, 1), 0.0)
            present = (sup > 0).sum(axis=-1)
            total = np.where(sup > 0, f, 0.0).sum(axis=-1)
            # A replicate that drew no disease row has no macro-F1: nan, dropped below.
            return np.where(present > 0, total / np.maximum(present, 1), np.nan)

        one = np.ones(len(y))
        point = float(f1(one, p)) - (float(f1(one, p_ref)) if p_ref is not None else 0.0)
        reps = f1(self.W, p) - (f1(self.W, p_ref) if p_ref is not None else 0.0)
        reps = reps[np.isfinite(reps)]
        lo, hi = np.percentile(reps, [2.5, 97.5])
        return (point, float(lo), float(hi))


def _fmt(t, pct=False, signed=False) -> str:
    p, lo, hi = t
    if p != p:
        return "n/a"
    k = 100.0 if pct else 1.0
    s = "+" if signed else ""
    return f"{p * k:{s}.3f} [{lo * k:{s}.3f}, {hi * k:{s}.3f}]" if not pct else \
        f"{p * k:{s}.1f} [{lo * k:{s}.1f}, {hi * k:{s}.1f}]"


def attribute_vote_step(R: Rows, vote: np.ndarray, *, small_area: float, low_conf: float,
                        lowres_upscale: float) -> np.ndarray:
    """One cause per row for the frame-member -> mean-vote step.

    ``lost`` rows (frame member right, vote wrong), first matching cause wins:

    * ``lost:small_or_lowconf`` - a crop under ``small_area`` or under
      ``low_conf`` was in the vote, and dropping those crops (frame kept)
      makes the vote right;
    * ``lost:dilution`` - at least one crop was itself right, the mean was not;
    * ``lost:all_crops_wrong_lowres`` - every crop wrong and the median crop is
      upscaled more than ``lowres_upscale`` to reach the classifier resize;
    * ``lost:all_crops_wrong_context`` - every crop wrong at adequate resolution
      (the crop lacks what the frame shows).

    ``won`` rows (frame wrong, vote right) are ``won:crops_fix``; the rest are
    ``same``.
    """
    member = R.whole_member.argmax(axis=1)
    out = np.full(R.n, "same", dtype=object)
    for i in range(R.n):
        y = R.y[i]
        if member[i] == y and vote[i] != y:
            c = R.crops[i]
            bad = (c["area"] < small_area) | (c["conf"] < low_conf)
            if bad.any():
                keep = ~bad
                P = np.concatenate([c["p"][keep], R.whole_member[i][None, :]])
                if int(np.argmax(P.mean(axis=0))) == y:
                    out[i] = "lost:small_or_lowconf"
                    continue
            crop_pred = c["p"].argmax(axis=1)
            if (crop_pred == y).any():
                out[i] = "lost:dilution"
            elif float(np.median(c["upscale"])) > lowres_upscale:
                out[i] = "lost:all_crops_wrong_lowres"
            else:
                out[i] = "lost:all_crops_wrong_context"
        elif member[i] != y and vote[i] == y:
            out[i] = "won:crops_fix"
    return out


def build_report(payload: dict, *, n_boot: int = 2000, seed: int = 0,
                 small_area: float = SMALL_AREA, low_conf: float = LOW_CONF,
                 lowres_upscale: float = LOWRES_UPSCALE) -> dict:
    R = Rows(payload)
    B = Boot(R.groups, n_boot, seed)
    names = R.names
    y = R.y
    rules = vote_rules()
    vote = R.vote(rules["current (equal mean, frame weight 1)"])
    inst = {
        "S0 whole, original file, alone": R.whole_orig.argmax(1),
        "S1 whole, upload size, alone": R.whole_alone.argmax(1),
        "S2 whole, upload, in crop batch": R.whole_member.argmax(1),
        "S3 mean vote (no gates)": vote,
        "S4 served verdict": R.served,
    }
    keys = list(inst)
    classes = [c for c in names if (y == names.index(c)).any()]
    rep: dict = {
        "instrument": {
            "bundle": payload["bundle"], "selection": payload["selection"],
            "upload_max_side": payload["upload_max_side"], "temperature": R.T,
            "fold_whole_frame_vote": payload["fold_whole_frame_vote"],
            "n_rows": R.n, "n_families": B.n_families,
            "families_from_manifest": int(sum(r["group_from_manifest"] for r in R.rows)),
            "n_boot": n_boot, "ci": 0.95, "resampling_unit": "capture family",
            "thresholds": {"small_area": small_area, "low_conf": low_conf,
                           "lowres_upscale": lowres_upscale},
        },
    }
    # Consistency: the recorded vote must equal the served argmax where no gate fired.
    ungated = ~np.isin(R.reason, ["ood", "image_quality"])
    served_cls = np.array([names.index(r["served"]["class_name"])
                           if r["served"]["class_name"] in names else ABSTAIN
                           for r in R.rows])
    rep["consistency"] = {
        "vote_vs_served_class_mismatch": int(((vote != served_cls) & ungated).sum()),
        "ungated_rows": int(ungated.sum()),
    }
    # 1. Step decomposition.
    steps = []
    for k_i, k in enumerate(keys):
        corr = (inst[k] == y)
        row = {"instrument": k, "accuracy": B.rate(corr),
               "disease_macro_f1": B.macro_f1(y, inst[k], names),
               "recall": {c: B.rate(corr, y == names.index(c)) for c in classes}}
        if k_i:
            prev = inst[keys[k_i - 1]] == y
            d = corr.astype(float) - prev
            row["delta_vs_prev"] = B.rate(d)
            row["delta_f1_vs_prev"] = B.macro_f1(y, inst[k], names, inst[keys[k_i - 1]])
            row["lost"] = int((prev & ~corr).sum())
            row["won"] = int((~prev & corr).sum())
            row["delta_recall_vs_prev"] = {c: B.rate(d, y == names.index(c)) for c in classes}
        steps.append(row)
    total = (inst[keys[-1]] == y).astype(float) - (inst[keys[0]] == y)
    rep["steps"] = steps
    rep["total_delta"] = {"all": B.rate(total),
                          **{c: B.rate(total, y == names.index(c)) for c in classes}}
    rep["per_class_n"] = {c: {"rows": int((y == names.index(c)).sum()),
                              "families": B.families(y == names.index(c))} for c in classes}
    # 2. Cause attribution of the vote step + gate step.
    cause = attribute_vote_step(R, vote, small_area=small_area, low_conf=low_conf,
                                lowres_upscale=lowres_upscale)
    gate_lost = (vote == y) & (R.served != y)
    cause_names = ["lost:small_or_lowconf", "lost:dilution", "lost:all_crops_wrong_lowres",
                   "lost:all_crops_wrong_context", "won:crops_fix"]
    causes = {}
    for cn in cause_names:
        ind = (cause == cn).astype(float)
        causes[cn] = {"all": {"rows": int(ind.sum()), "rate": B.rate(ind)},
                      **{c: {"rows": int(ind[y == names.index(c)].sum()),
                             "rate": B.rate(ind, y == names.index(c))} for c in classes}}
    for reason in ("image_quality", "ood"):
        ind = (gate_lost & (R.reason == reason)).astype(float)
        causes[f"gate:{reason}"] = {
            "all": {"rows": int(ind.sum()), "rate": B.rate(ind)},
            **{c: {"rows": int(ind[y == names.index(c)].sum()),
                   "rate": B.rate(ind, y == names.index(c))} for c in classes}}
    rep["causes"] = causes
    # What the crops said on the rows the vote lost, per true class.
    crop_said: dict = {}
    for i in np.where(np.char.startswith(cause.astype(str), "lost:"))[0]:
        c = names[y[i]]
        for k in R.crops[i]["p"].argmax(axis=1):
            crop_said.setdefault(c, Counter())[names[k]] += 1
    rep["crop_predictions_on_lost_rows"] = {c: dict(v.most_common()) for c, v in
                                            crop_said.items()}
    # 3. Detector: no-box and crop counts.
    rep["detector"] = {c: {"no_box_rate": B.rate(R.no_box.astype(float), y == names.index(c)),
                           "mean_crops": float(R.n_crops[y == names.index(c)].mean()),
                           "size_fallback_rows": int(sum(R.rows[i]["size_fallback"]
                                                         for i in np.where(
                                                             y == names.index(c))[0]))}
                       for c in classes}
    # 4. Crop-member accuracy by box property, against the frame on the same rows.
    crop_rows, crop_feat = [], {"area": [], "conf": [], "upscale": [], "aspect": []}
    crop_ok, frame_ok = [], []
    member = R.whole_member.argmax(1)
    for i in range(R.n):
        c = R.crops[i]
        for j in range(len(c["conf"])):
            crop_rows.append(i)
            for f in crop_feat:
                crop_feat[f].append(c[f][j])
            crop_ok.append(int(np.argmax(c["p"][j])) == y[i])
            frame_ok.append(member[i] == y[i])
    crop_rows_a = np.array(crop_rows, dtype=np.int64)
    bins = {"area": [0.005, 0.02, 0.05, 0.15, 0.4, 1.01],
            "conf": [0.0, 0.25, 0.4, 0.6, 0.8, 1.01],
            "upscale": [0.0, 0.5, 1.0, 1.5, 3.0, 1e9],
            "aspect": [1.0, 1.5, 2.5, 4.0, 1e9]}
    if crop_rows:
        Bc = B.take(crop_rows_a)
        ok = np.array(crop_ok, dtype=float)
        fok = np.array(frame_ok, dtype=float)
        ycrop = y[crop_rows_a]
        by_bin: dict = {}
        for f, edges in bins.items():
            v = np.array(crop_feat[f])
            tab = []
            for lo, hi in zip(edges[:-1], edges[1:], strict=True):
                m = (v >= lo) & (v < hi)
                if not m.any():
                    continue
                ent = {"bin": [lo, hi], "crops": int(m.sum()),
                       "families": Bc.families(m),
                       "crop_acc": Bc.rate(ok, m), "frame_acc_same_rows": Bc.rate(fok, m),
                       "crop_minus_frame": Bc.rate(ok - fok, m)}
                for c in ("nutrient_deficiency",):
                    if c in names:
                        mc = m & (ycrop == names.index(c))
                        if mc.any():
                            ent[f"{c}:crops"] = int(mc.sum())
                            ent[f"{c}:crop_minus_frame"] = Bc.rate(ok - fok, mc)
                tab.append(ent)
            by_bin[f] = tab
        rep["crop_member_by_bin"] = by_bin
        rep["crop_member_by_class"] = {
            c: {"crops": int((ycrop == names.index(c)).sum()),
                "crop_acc": Bc.rate(ok, ycrop == names.index(c)),
                "frame_acc_same_rows": Bc.rate(fok, ycrop == names.index(c)),
                "crop_minus_frame": Bc.rate(ok - fok, ycrop == names.index(c))}
            for c in classes if (ycrop == names.index(c)).any()}
    # 5. Vote step by number of crops.
    d_vote = (vote == y).astype(float) - (member == y)
    rep["vote_step_by_n_crops"] = {
        str(k): {"rows": int((R.n_crops == k).sum()), "delta": B.rate(d_vote, R.n_crops == k)}
        for k in sorted(set(R.n_crops.tolist()))}
    # 6. Simulated vote rules (hypotheses: selected on this slice).
    sims = {}
    cur_ok = (vote == y).astype(float)
    for name, rule in rules.items():
        pred = vote if name.startswith("current") else R.vote(rule)
        ok = (pred == y).astype(float)
        sims[name] = {
            "accuracy": B.rate(ok), "delta_accuracy": B.rate(ok - cur_ok),
            "disease_macro_f1": B.macro_f1(y, pred, names),
            "delta_disease_macro_f1": B.macro_f1(y, pred, names, vote),
            "recall": {c: B.rate(ok, y == names.index(c)) for c in classes},
            "delta_recall": {c: B.rate(ok - cur_ok, y == names.index(c)) for c in classes},
            "changed_rows": int((pred != vote).sum()),
        }
    rep["simulated_rules"] = sims
    rep["simulated_rules_note"] = (
        "Selected on the scored slice: hypotheses for a held-out check, not results. "
        "Rules act on the mean vote before gates (instrument S3).")
    return rep


def render_markdown(rep: dict) -> str:
    ins = rep["instrument"]
    b = ins["bundle"]
    out = [f"# Crop-vs-whole gap: {b.get('model_version', '?')} "
           f"({b.get('bundle_id', b.get('selected_classifier', '?'))})", ""]
    sel = ins["selection"]
    out.append(f"Instrument: {ins['n_rows']} rows, {ins['n_families']} capture families "
               f"({ins['families_from_manifest']} rows with a manifest family); eval tree "
               f"`{sel['eval_dir']}`, split_hint `{sel['split_hint'] or '-'}`, provenance "
               f"`{sel['provenance'] or 'off'}`, through version "
               f"`{sel['eval_through_version'] or '-'}`; upload long side "
               f"{ins['upload_max_side']}; T={ins['temperature']:.4f}; "
               f"{ins['n_boot']} family-bootstrap replicates, 95 % percentile intervals.")
    out.append(f"Consistency: recorded vote vs served class mismatches on ungated rows: "
               f"{rep['consistency']['vote_vs_served_class_mismatch']} of "
               f"{rep['consistency']['ungated_rows']}.")
    out += ["", "## Steps (accuracy, all rows; pp)", "",
            "| instrument | accuracy | delta vs previous | lost / won | disease mF1 "
            "(present classes) | delta mF1 |", "|---|---|---|---|---|---|"]
    for s in rep["steps"]:
        out.append(f"| {s['instrument']} | {_fmt(s['accuracy'], True)} | "
                   f"{_fmt(s['delta_vs_prev'], True, True) if 'delta_vs_prev' in s else ''} | "
                   f"{str(s['lost']) + ' / ' + str(s['won']) if 'lost' in s else ''} | "
                   f"{_fmt(s['disease_macro_f1'])} | "
                   f"{_fmt(s['delta_f1_vs_prev'], signed=True) if 'delta_f1_vs_prev' in s else ''} |")
    out.append(f"\nTotal S4 - S0 accuracy: {_fmt(rep['total_delta']['all'], True, True)} pp")
    classes = list(rep["per_class_n"])
    out += ["", "## Per class: recall by step (pp), delta S3 - S2 and S4 - S0", "",
            "| class | rows | fam | " + " | ".join(s["instrument"].split()[0] for s in rep["steps"])
            + " | vote step S3-S2 | total S4-S0 |",
            "|---|---|---|" + "---|" * (len(rep["steps"]) + 2)]
    for c in classes:
        n = rep["per_class_n"][c]
        cells = [f"{s['recall'][c][0] * 100:.1f}" for s in rep["steps"]]
        out.append(f"| {c} | {n['rows']} | {n['families']} | " + " | ".join(cells) + " | "
                   f"{_fmt(rep['steps'][3]['delta_recall_vs_prev'][c], True, True)} | "
                   f"{_fmt(rep['total_delta'][c], True, True)} |")
    out += ["", "## Causes (rows; rate per 100 rows of the class, family CI)", "",
            "| cause | all | " + " | ".join(classes) + " |",
            "|---|---|" + "---|" * len(classes)]
    for cn, v in rep["causes"].items():
        cells = [f"{v[c]['rows']}: {_fmt(v[c]['rate'], True)}" if v[c]["rows"] else "0"
                 for c in classes]
        out.append(f"| {cn} | {v['all']['rows']}: {_fmt(v['all']['rate'], True)} | "
                   + " | ".join(cells) + " |")
    out += ["", "Crop argmax on lost rows, by true class: " + "; ".join(
        f"{c}: {d}" for c, d in rep["crop_predictions_on_lost_rows"].items())]
    out += ["", "## Detector", "", "| class | no-box rate | mean crops | size fallback rows |",
            "|---|---|---|---|"]
    for c, v in rep["detector"].items():
        out.append(f"| {c} | {_fmt(v['no_box_rate'], True)} | {v['mean_crops']:.2f} | "
                   f"{v['size_fallback_rows']} |")
    if "crop_member_by_bin" in rep:
        out += ["", "## Crop member vs frame member on the same rows (pp)", ""]
        for f, tab in rep["crop_member_by_bin"].items():
            out += [f"### by {f}", "", "| bin | crops | fam | crop acc | frame acc | "
                    "crop - frame | nutrient crops | nutrient crop - frame |",
                    "|---|---|---|---|---|---|---|---|"]
            for e in tab:
                out.append(f"| {e['bin'][0]:g}-{e['bin'][1]:g} | {e['crops']} | {e['families']} | "
                           f"{_fmt(e['crop_acc'], True)} | {_fmt(e['frame_acc_same_rows'], True)} | "
                           f"{_fmt(e['crop_minus_frame'], True, True)} | "
                           f"{e.get('nutrient_deficiency:crops', 0)} | "
                           f"{_fmt(e['nutrient_deficiency:crop_minus_frame'], True, True) if 'nutrient_deficiency:crop_minus_frame' in e else ''} |")
            out.append("")
        out += ["### by class", "", "| class | crops | crop acc | frame acc | crop - frame |",
                "|---|---|---|---|---|"]
        for c, e in rep["crop_member_by_class"].items():
            out.append(f"| {c} | {e['crops']} | {_fmt(e['crop_acc'], True)} | "
                       f"{_fmt(e['frame_acc_same_rows'], True)} | "
                       f"{_fmt(e['crop_minus_frame'], True, True)} |")
    out += ["", "## Vote step (S3 - S2) by number of crops", "", "| crops | rows | delta pp |",
            "|---|---|---|"]
    for k, v in rep["vote_step_by_n_crops"].items():
        out.append(f"| {k} | {v['rows']} | {_fmt(v['delta'], True, True)} |")
    out += ["", "## Simulated vote rules (HYPOTHESES, selected on this slice)", "",
            rep["simulated_rules_note"], "",
            "| rule | rows changed | accuracy | delta acc vs current | delta disease mF1 | "
            + " | ".join(f"d recall {c}" for c in classes) + " |",
            "|---|---|---|---|---|" + "---|" * len(classes)]
    for name, s in rep["simulated_rules"].items():
        out.append(f"| {name} | {s['changed_rows']} | {_fmt(s['accuracy'], True)} | "
                   f"{_fmt(s['delta_accuracy'], True, True)} | "
                   f"{_fmt(s['delta_disease_macro_f1'], signed=True)} | "
                   + " | ".join(_fmt(s["delta_recall"][c], True, True) for c in classes) + " |")
    return "\n".join(out) + "\n"


def cmd_report(args) -> None:
    payload = json.loads(Path(args.rows).read_text(encoding="utf-8"))
    rep = build_report(payload, n_boot=args.boot, seed=args.seed, small_area=args.small_area,
                       low_conf=args.low_conf, lowres_upscale=args.lowres_upscale)
    md = render_markdown(rep)
    if args.out:
        args.out.write_text(json.dumps(rep, indent=1, default=float), encoding="utf-8")
    if args.md:
        args.md.write_text(md, encoding="utf-8")
    print(md)


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = argparse.ArgumentParser(add_help=False)
    r.add_argument("--bundle", type=Path, required=True)
    r.add_argument("--eval-dir", type=Path, required=True)
    r.add_argument("--manifest", type=Path)
    r.add_argument("--split-hint", default="")
    r.add_argument("--provenance", default="all",
                   help="as paired_eval; '' scores every image of the tree")
    r.add_argument("--eval-through-version")
    r.add_argument("--upload-max-side", type=int, default=DEFAULT_UPLOAD_MAX_SIDE,
                   help="app upload long side (0 = score the file as is)")
    r.add_argument("--workers", type=int, default=1)
    r.add_argument("--threads", type=int, default=2, help="ONNX intra-op threads per worker")
    r.add_argument("--limit", type=int, default=0, help="stratified smoke slice")
    r.add_argument("--out", type=Path, required=True)
    sub.add_parser("record", parents=[r], help="keep every member").set_defaults(fn=cmd_record)
    sw = sub.add_parser("sweep", parents=[r], help="paired margin x vote grid with family CV")
    sw.add_argument("--margins", nargs="+", type=float, default=[0.0, 0.15, 0.3, 0.5])
    sw.add_argument("--cache", type=Path, required=True)
    sw.add_argument("--md", type=Path, required=True)
    sw.add_argument("--boot", type=int, default=2000)
    sw.add_argument("--seed", type=int, default=275)
    sw.add_argument("--expected-rows", type=int)
    sw.set_defaults(fn=cmd_sweep)
    d = sub.add_parser("derive-manifest",
                       help="fill blank first_seen / family from a run's stamped manifest")
    d.add_argument("--manifest", type=Path, required=True, help="published manifest.csv")
    d.add_argument("--run-manifest", type=Path, required=True,
                   help="the run's analysis/supplement_manifest_next.csv")
    d.add_argument("--out", type=Path, required=True)
    d.set_defaults(fn=cmd_derive_manifest)
    p = sub.add_parser("report", help="split the gap by cause; simulate vote rules")
    p.add_argument("rows", type=Path)
    p.add_argument("--out", type=Path)
    p.add_argument("--md", type=Path)
    p.add_argument("--boot", type=int, default=2000)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--small-area", type=float, default=SMALL_AREA)
    p.add_argument("--low-conf", type=float, default=LOW_CONF)
    p.add_argument("--lowres-upscale", type=float, default=LOWRES_UPSCALE)
    p.set_defaults(fn=cmd_report)
    args = ap.parse_args(argv)
    args.fn(args)


if __name__ == "__main__":
    main()
