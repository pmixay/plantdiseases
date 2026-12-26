"""Offline comparison on a verified gamma bundle. No training or serving imports of this tool.

From server/ with numpy, scipy, Pillow and onnxruntime installed::

    python tools/ood_compare.py --bundle models --fit val/conformal_cal \
      --cal val/temperature_cal --eval val/realworld --near artificial --out scores.json

Each tree has class/image.jpg and class/image.json. Use only independently
held out evaluation data (including with respect to the shipped bank and T).
Near is evaluation-only, under not_a_plant/. For an uncapped, class-ordered §6
bank, --ordered-bank instead of --fit recovers class blocks using the matching
analysis/model_card.json. Do not use it with a shuffled loader.

The optional precision comparison needs this run's pre-quantization ONNX
and the §6 notebook callbacks. In that kernel with server/ on sys.path::

    from tools import ood_compare
    ood_compare.main(["--bundle", "models", "--fp32", "scratch/classifier.onnx",
                      "--fit", "val/conformal_cal", "--cal", "val/temperature_cal",
                      "--eval", "val/realworld", "--out", "precision.json"],
                     make_int8=_ood_lab_int8, temperature=_ood_lab_temperature)

Only the notebook can generate variants and calibrate their temperatures.
All temporary graphs live outside the bundle. Set OPENBLAS_NUM_THREADS=1.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pipeline as runtime  # noqa: E402
from classifier import DiseaseClassifier  # noqa: E402
from ood import EmbeddingOODScorer, _l2_normalize  # noqa: E402

NAP = "not_a_plant"


@dataclass(frozen=True)
class Row:
    path: Path
    label: str
    source: str
    family: str
    plant: tuple[str, str]
    fallback: bool


def read_tree(root, names, *, near=False):
    rows = []
    for path in sorted(root.rglob("*")):
        if path.suffix.lower() not in {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".tif", ".tiff"}:
            continue
        label = path.relative_to(root).parts[0]
        if label not in names or (near and label != NAP):
            raise ValueError(f"Unexpected class for {path}")
        meta = json.loads(path.with_suffix(".json").read_text())
        source = (meta.get("source") or "").strip()
        family = (meta.get("capture_family_id") or "").strip()
        plant = (meta.get("plant_id") or family).strip()
        if not source or not plant:
            raise ValueError(f"Missing source or family for {path}")
        # Keep the notebook's source-qualified group when a public dataset
        # only supplies the observation id. Explicit family ids are global.
        # Legacy supplement rows use the notebook's stem-based plant ID.
        # Output counts expose that weaker independence assumption.
        rows.append(Row(path, label, source, family or f"{source}:{plant}", (source, plant), not family))
    if not rows:
        raise ValueError(f"No images in {root}")
    return rows


def check_splits(**splits):
    seen = {}
    for split, rows in splits.items():
        for r in rows:
            if split in ("fit", "cal"):
                meta = json.loads(r.path.with_suffix(".json").read_text())
                provenance = (json.dumps(meta) + str(r.path)).lower()
                if (
                    "plantvision-ood-benchmark" in provenance
                    or "flower-leaf-diseases-dataset-new-and-update" in provenance
                    or ("aditisalvi04" in provenance and "hibiscus" in provenance)
                ):
                    raise ValueError(f"Benchmark provenance in {split}: {r.path}")
            for key in (r.family, r.plant, hashlib.sha256(r.path.read_bytes()).digest()):
                prior = seen.setdefault(key, split)
                if prior != split:
                    raise ValueError(f"Overlapping family, plant or file in {prior} and {split}: {r.path}")


def counts(rows):
    return dict(
        rows=len(rows),
        families=len({r.family for r in rows}),
        plant_id_fallback=sum(r.fallback for r in rows),
        sources=dict(Counter(r.source for r in rows)),
        classes=dict(Counter(r.label for r in rows)),
    )


class Gaussian:
    """Shared within-class covariance with fixed isotropic ridge, on unit features."""

    def __init__(self, x, labels):
        _, y = np.unique(labels, return_inverse=True)
        self.means = np.stack([x[y == i].mean(0) for i in range(y.max() + 1)])
        centered = x - self.means[y]
        cov = centered.T @ centered / len(x)
        scale = np.trace(cov) / x.shape[1]
        if not scale > 0:
            raise ValueError("No within-class variation")
        self.precision = np.linalg.inv(cov + 0.01 * scale * np.eye(x.shape[1]))
        self.offsets = ((self.means @ self.precision) * self.means).sum(1)

    def distance(self, x):
        # Evaluate the quadratic form once per query, not per query/class pair.
        proj = x @ self.precision
        return (proj * x).sum(1) + (self.offsets - 2 * proj @ self.means.T).min(1)


class Scores:
    def __init__(self, features, labels, bank):
        x = _l2_normalize(features.astype(float))
        self.conditional = Gaussian(x, labels)
        self.background = Gaussian(x, np.zeros(len(labels)))
        self.bank = bank

    def members(self, x, logits, nap):
        unit = _l2_normalize(x.astype(float))
        maha = self.conditional.distance(unit)
        plant = np.delete(logits.astype(float), nap, axis=1)
        result = {
            "knn": np.array([self.bank.score(e) for e in x]),
            "maha++": maha,
            "relative": maha - self.background.distance(unit),
            "maxlogit": -plant.max(1),
            "energy": -np.logaddexp.reduce(plant, axis=1),
        }
        if not np.isfinite(list(result.values())).all():
            raise ValueError("Non-finite score")
        return result


def load_image(path):
    # §6 approximates the phone's upload before the detector and blur gate.
    with Image.open(path) as im:
        if max(im.size) <= 1024:
            return im.convert("RGB")
        ratio = 1024 / max(im.size)
        size = tuple(max(1, int(v * ratio)) for v in im.size)
        if im.format == "JPEG":
            im.draft("RGB", size)
        return im.convert("RGB").resize(size, Image.Resampling.BILINEAR)


def forward(model, images):
    z, x = model._onnx_forward(model._preprocess_batch(images))
    if x is None or not np.isfinite(x).all() or not np.isfinite(z).all():
        raise ValueError("Missing or non-finite graph output")
    return z, x


@dataclass
class Photo:
    single: tuple
    served: tuple | None
    confidence: float


def infer(model, detector, row, margin=0.0):
    img = load_image(row.path)
    single = forward(model, [img])
    if runtime._variance_of_laplacian(img) < runtime.BLUR_LAPLACIAN_FLOOR:
        return Photo(single, None, 0.0)
    found = detector.detect(img)
    if not found["detections"]:
        return Photo(single, single, 0.0)
    pipe = runtime.PlantDiseasePipeline
    sized = pipe._size_filter(found["detections"], img.size)
    ranked = sorted(sized, key=lambda d: -d["confidence"])[: pipe._MAX_RECLASSIFY]
    images = [pipe._extract_crop(img, box, margin) for box in ranked]
    if runtime.FOLD_WHOLE_FRAME_VOTE:
        images.append(img)
    return Photo(single, forward(model, images), float(found["confidence"]))


def summarize(photos, mode, model, scoring, temperature, head_floor):
    names = model.CLASS_NAMES
    nap = names.index(NAP)
    pairs = [getattr(p, mode) for p in photos]
    logits, features = (np.concatenate(a) for a in zip(*pairs, strict=True))
    offsets = np.cumsum([0] + [len(pair[0]) for pair in pairs[:-1]])
    members = scoring.members(features, logits, nap)
    scores = {k: np.minimum.reduceat(v, offsets) for k, v in members.items()}
    probs = [
        runtime._apply_temperature(model._format_result_from_logits(z)["all_probs"], temperature)
        for z in logits
    ]
    votes = [
        runtime._fold_votes(probs[start:end], names)
        for start, end in zip(offsets, [*offsets[1:], len(probs)], strict=True)
    ]
    scores["head"] = np.array([v[NAP] for v in votes])
    natural = np.array([max(v, key=v.get) == NAP for v in votes])
    # Feed a true classifier term to the real gate to recover the mask
    # allowed through both vetoes. All scores below use strict >.
    eligible = np.array(
        [
            runtime._decide_nap_route(
                class_name=max(v, key=v.get),
                class_names=names,
                det_conf=p.confidence,
                ood_score=1.0,
                ood_threshold=0.0,
                ml_floor=0.0,
                max_logit=0.0,
                head_nap=v[NAP],
                head_mass_floor=head_floor,
            )[0]
            for p, v in zip(photos, votes, strict=True)
        ]
    )
    return scores, natural, eligible


def fusion(cal, test):
    """Equal-weight kNN and log-odds of NAP, scaled on calibration plants."""

    def parts(s):
        p = np.clip(s["head"], 1e-12, 1 - 1e-12)
        return np.stack([s["knn"], np.log(p) - np.log1p(-p)])

    a = parts(cal)
    scale = a.std(1, keepdims=True)
    if not np.all(scale > 0):
        raise ValueError("Constant fusion component")
    for s in (cal, test):
        s["fused"] = ((parts(s) - a.mean(1, keepdims=True)) / scale).mean(0)


def matched_cutoff(eligible_scores, budget):
    """Mid-gap rule. Never spend more than budget on tied calibration scores."""
    x = np.sort(eligible_scores)[::-1]
    if not len(x):
        raise ValueError("No gate-eligible calibration plants")
    if not budget:
        return float(x[0])
    if budget == len(x):
        return float(np.nextafter(x[-1], -np.inf))
    return float((x[budget - 1] + x[budget]) / 2)


def decisions(cal, test, mask, natural, eligible, shipped=None):
    """Frozen marginal 95% ID cutoffs and equal total rejection on calibration plants."""
    fusion(cal, test)
    thresholds = {k: float(np.quantile(v, 0.95)) for k, v in cal.items()}
    budget = int(np.sum(mask & (cal["knn"] > thresholds["knn"])))
    # Re-cut kNN too, separating a change of decision rule from a change of signal.
    matched = {key: matched_cutoff(v[mask], budget) for key, v in cal.items()} if mask.any() else {}
    rejects = {"natural": natural, "ceiling": natural | eligible}
    for prefix, cuts in [("p95", thresholds), ("matched", matched)]:
        for key, threshold in cuts.items():
            rejects[f"{prefix}/{key}"] = natural | (eligible & (test[key] > threshold))
    if shipped is not None:
        rejects["as_shipped"] = natural | (eligible & (test["knn"] > shipped))
    return thresholds, matched, rejects


def family_weights(rows, reps, seed):
    """First row is the point estimate. Each draw repeats whole families."""
    keys, group = np.unique([r.family for r in rows], return_inverse=True)
    rng = np.random.default_rng(seed)
    draws = rng.multinomial(len(keys), np.full(len(keys), 1 / len(keys)), size=reps)
    w = np.vstack([np.ones(len(rows)), draws[:, group]])
    return w / w.sum(1, keepdims=True)


def auc(plant, negative, wp, wn):
    """P(score_plant < score_negative) + half ties. Shared bootstrap weights."""
    order = np.argsort(plant)
    left = np.searchsorted(plant[order], negative)
    right = np.searchsorted(plant[order], negative, side="right")
    out = np.empty(len(wp))
    for i in range(0, len(wp), 128):
        j = i + 128
        cdf = np.pad(wp[i:j, order].cumsum(1), ((0, 0), (1, 0)))
        out[i:j] = ((cdf[:, left] + cdf[:, right]) * wn[i:j]).sum(1) / 2
    return out


def interval(samples):
    return [float(samples[0]), *np.quantile(samples[1:], [0.025, 0.975]).tolist()]


def compare(samples, baseline):
    return {k: {"value": interval(v), "delta": interval(v - samples[baseline])} for k, v in samples.items()}


def evaluate(rows, near, scores, thresholds, rejects, reps):
    """ID is positive. FPR95 uses the frozen calibration cutoff, never a test quantile."""
    plant = np.array([r.label != NAP for r in rows])
    negative = ~plant & ~near
    masks = {"plants": plant, "held": negative, "near": near}
    for source in sorted({r.source for r, keep in zip(rows, negative, strict=True) if keep}):
        masks["source/" + source] = negative & np.array([r.source == source for r in rows])
    if not plant.any():
        raise ValueError("No evaluation plants")
    wp = family_weights([r for r in rows if r.label != NAP], reps, 43)
    summary, draws = {}, {}
    for i, (name, mask) in enumerate(masks.items()):
        if not mask.any():
            continue
        subset = [r for r, m in zip(rows, mask, strict=True) if m]
        w = wp if name == "plants" else family_weights(subset, reps, 101 + i)
        metrics = {}
        if name != "plants":
            metrics["auc"] = {k: auc(s[plant], s[mask], wp, w) for k, s in scores.items()}
        metrics["tpr" if name == "plants" else "fpr95"] = {
            k: w @ (s[mask] <= thresholds[k]) for k, s in scores.items()
        }
        if rejects:
            metrics["false_reject" if name == "plants" else "accepted"] = {
                k: w @ (v[mask] if name == "plants" else ~v[mask]) for k, v in rejects.items()
            }
        summary[name] = {"n": counts(subset)}
        for metric, samples in metrics.items():
            baseline = "p95/knn" if metric in {"false_reject", "accepted"} else "knn"
            summary[name][metric] = compare(samples, baseline)
            if "matched/knn" in samples:
                for key, v in samples.items():
                    summary[name][metric][key]["vs_matched"] = interval(v - samples["matched/knn"])
            if "as_shipped" in samples:
                for key, v in samples.items():
                    summary[name][metric][key]["vs_shipped"] = interval(v - samples["as_shipped"])
            draws[name, metric] = samples
    return summary, draws


def analyze(photos, cal, test, near, model, scoring, temp, floor, shipped, reps):
    output, draws = {}, {}
    for mode in ("single", "served"):
        valid = np.array([getattr(p, mode) is not None for p in photos])
        keep = valid[len(cal) :]
        rows = [r for r, ok in zip(test, keep, strict=True) if ok]
        calibration = [r for r, ok in zip(cal, valid[: len(cal)], strict=True) if ok and r.label != NAP]
        use = [
            p
            for p, r, ok in zip(photos[: len(cal)], cal, valid[: len(cal)], strict=True)
            if ok and r.label != NAP
        ]
        rest = [p for p, ok in zip(photos[len(cal) :], keep, strict=True) if ok]
        a, _, mask = summarize(use, mode, model, scoring, temp, floor)
        b, natural, eligible = summarize(rest, mode, model, scoring, temp, floor)
        thresholds, matched, rejects = decisions(a, b, mask, natural, eligible, shipped)
        stats, samples = evaluate(rows, near[keep], b, thresholds, rejects if mode == "served" else {}, reps)
        output[mode] = dict(thresholds=thresholds, calibration_plants=counts(calibration), stats=stats)
        if mode == "served":
            output[mode].update(
                matched=matched,
                eligible_cal=int(mask.sum()),
                shipped_overlay_cal=int((mask & (a["knn"] > shipped)).sum()) if shipped is not None else None,
                overlay_cal={k: int((mask & (a[k] > v)).sum()) for k, v in matched.items()},
            )
        draws[mode] = samples
    return output, draws


def precision_deltas(a, b):
    result = {}
    for mode in a:
        for (subset, metric), samples in a[mode].items():
            result.setdefault(mode, {}).setdefault(subset, {})[metric] = {
                # One precision may have no eligible calibration plants.
                # A matched cutoff is then undefined for that graph.
                k: interval(v - b[mode][subset, metric][k])
                for k, v in samples.items()
                if k in b[mode][subset, metric]
            }
    return result


def variants(fp32, root, pipeline, *, make_int8=None):
    if not fp32:
        yield "bundle", pipeline.classifier, pipeline.verified_bundle.classifier_path
        return
    import onnx

    graph = onnx.load(str(fp32), load_external_data=False).graph
    if any(
        n.op_type in {"DynamicQuantizeLinear", "MatMulInteger", "QuantizeLinear", "DequantizeLinear"}
        for n in graph.node
    ):
        raise ValueError("--fp32 must be the unquantized classifier")
    del graph

    # Load the same preprocessing metadata with each explicit research graph.
    shutil.copyfile(pipeline.verified_bundle.root / "classes.json", root / "classes.json")
    for tag in ("fp32", "tensor", "channel"):
        path = root / (tag + ".onnx")
        if tag == "fp32":
            shutil.copyfile(fp32, path)
        else:
            make_int8(fp32, path, per_channel=tag == "channel")
        yield tag, DiseaseClassifier(path, exact_model_path=True), path


def benchmark(scoring, features):
    def elapsed(call):
        values = []
        for x in features[:200]:
            start = time.perf_counter_ns()
            call(x)
            values.append((time.perf_counter_ns() - start) / 1e3)
        return float(np.median(values[5:]))

    return (
        dict(
            knn_us=elapsed(scoring.bank.score),
            maha_us=elapsed(lambda x: scoring.conditional.distance(_l2_normalize(x[None].astype(float)))),
            n=min(len(features), 200) - 5,
        )
        if len(features) > 5
        else {}
    )


def bank_labels(card, run_id, names, n):
    """§6 removes NAP without reordering ImageFolder. Subsampling breaks this."""
    sizes = card["conformal_cal_counts"]
    if card["run_id"] != run_id or set(sizes) != set(names) or n > 4000:
        raise ValueError("Incompatible model card or capped bank")
    labels = [k for k in sorted(names) if k != NAP for _ in range(sizes[k])]
    if len(labels) != n:
        raise ValueError("Bank count disagrees with conformal_cal")
    return labels


def run(args, *, make_int8=None, temperature=None):
    import onnxruntime

    if args.fp32 and (make_int8 is None or temperature is None):
        raise ValueError("--fp32 requires the §6 notebook callbacks. See tools/ood_compare.py --help")
    os.environ["ONNX_INTRA_OP_THREADS"] = "1"
    from config import onnx_intra_op_threads

    if onnx_intra_op_threads() != 1:
        raise ValueError("Set ONNX_INTRA_OP_THREADS=1 in server configuration")
    pipe = runtime.PlantDiseasePipeline(
        args.bundle / "detector.onnx", args.bundle / "classifier.onnx", require_bundle_manifest=True
    )
    if pipe.embedding_ood is None or pipe._served_embedding_threshold is None:
        raise ValueError("This comparison needs a served kNN gate")
    names = pipe.classifier.CLASS_NAMES
    if args.ordered_bank and args.fp32:
        raise ValueError("Precision comparisons require --fit for per-graph reference embeddings")
    fit = [] if args.ordered_bank else [r for r in read_tree(args.fit, names) if r.label != NAP]
    if not args.ordered_bank and not 2 <= len(fit) <= 4000:
        raise ValueError("Provide 2 to 4000 reference plants (the §6 bank cap)")
    cal = read_tree(args.cal, names)
    test = read_tree(args.eval, names)
    near = read_tree(args.near, names, near=True) if args.near else []
    check_splits(fit=fit, cal=cal, test=test, near=near)
    all_rows = test + near
    if not any(r.label != NAP for r in test) or not any(r.label == NAP for r in all_rows):
        raise ValueError("Evaluation needs plants and negatives")
    if {r.family for r in test if r.label != NAP} & {r.family for r in test if r.label == NAP}:
        raise ValueError("Family spans plant and negative strata")
    output = dict(
        bundle_id=pipe.verified_bundle.manifest["bundle_id"],
        ort=onnxruntime.__version__,
        fit=counts(fit),
        cal=counts(cal),
        test=counts(test),
        near=counts(near),
        reps=args.reps,
    )
    samples = {}
    with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(args.jobs) as pool:
        for tag, model, path in variants(args.fp32, Path(tmp), pipe, make_int8=make_int8):
            print(tag, "reference", "ordered bank" if args.ordered_bank else len(fit), flush=True)
            if args.ordered_bank:
                card = json.loads((args.bundle / "analysis" / "model_card.json").read_text())
                bank = pipe.embedding_ood._bank
                labels = bank_labels(card, pipe.verified_bundle.manifest["run_id"], names, len(bank))
                output["fit"] = dict(ordered_bank=True, rows=len(bank), classes=dict(Counter(labels)))
            else:
                bank = np.stack(
                    list(pool.map(lambda r, model=model: forward(model, [load_image(r.path)])[1][0], fit))
                )
                labels = [r.label for r in fit]
            print(tag, "calibration and test", len(cal + all_rows), flush=True)
            photos = list(pool.map(lambda r, model=model: infer(model, pipe.detector, r, pipe.context_margin), cal + all_rows))
            temp, scorer, shipped = pipe.temperature, pipe.embedding_ood, pipe._served_embedding_threshold
            if args.fp32:
                z = np.concatenate([p.single[0] for p in photos[: len(cal)]])
                temp = temperature(z, [names.index(r.label) for r in cal])
                scorer = EmbeddingOODScorer(bank.astype(np.float16), pipe.embedding_ood.cfg)
                shipped = None
            scoring = Scores(bank, labels, scorer)
            stats, samples[tag] = analyze(
                photos,
                cal,
                all_rows,
                np.arange(len(all_rows)) >= len(test),
                model,
                scoring,
                temp,
                pipe.nap_head_mass_floor,
                shipped,
                args.reps,
            )
            stats.update(
                temperature=temp,
                sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                graph_bytes=path.stat().st_size,
                bank_rows=len(scorer._bank),
                benchmark=benchmark(scoring, np.concatenate([p.single[1] for p in photos[len(cal) :]])),
            )
            output[tag] = stats
            args.out.write_text(json.dumps(output, indent=2, allow_nan=False))
    if args.fp32:
        for a, b in [("channel", "fp32"), ("channel", "tensor"), ("tensor", "fp32")]:
            output[a + "-" + b] = precision_deltas(samples[a], samples[b])
    return output


def main(argv=None, *, make_int8=None, temperature=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    reference = parser.add_mutually_exclusive_group(required=True)
    reference.add_argument("--fit", type=Path)
    reference.add_argument("--ordered-bank", action="store_true")
    for key in ("bundle", "cal", "eval", "out", "near", "fp32"):
        parser.add_argument("--" + key, type=Path, required=key not in {"near", "fp32"})
    parser.add_argument("--jobs", type=int, default=4, choices=range(1, 33))
    parser.add_argument("--reps", type=int, default=2000)
    args = parser.parse_args(argv)
    if args.reps < 1:
        parser.error("--reps must be positive")
    output = run(args, make_int8=make_int8, temperature=temperature)
    args.out.write_text(json.dumps(output, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
