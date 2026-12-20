r"""Score the private OOD v3 tree with one or two manifest-bound bundles.

From server/ on an evaluation host with ample RAM (frontier uses ~8.3 GiB
for a single §6 batch, before overhead)::

    python tools/score_ood_v3.py --bundle gamma32=G --bundle frontier35=F \
        --benchmark V3 --served --threads 12 --out report.json

First bundle = incumbent. Default includes both §6 and paired_eval served.
Outputs aggregates only. --limit is a smoke test with no intervals or floors.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import sys
import time
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass
from decimal import ROUND_CEILING, ROUND_FLOOR, Decimal
from pathlib import Path, PurePosixPath

import numpy as np
import PIL
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bundle import Vote  # noqa: E402
from classifier import DiseaseClassifier  # noqa: E402
from config import onnx_intra_op_threads  # noqa: E402
from tools import ood_compare, paired_eval  # noqa: E402
from tools.crop_gap import DEFAULT_UPLOAD_MAX_SIDE  # noqa: E402

SCORCH = "leaf_scorch_underwatering"
NAP = "not_a_plant"
HEALTHY = "healthy"
ARM_CLASS = {"necrosis": SCORCH, "": HEALTHY, "non_plant": NAP, "difficult_plant": HEALTHY}
V3_COUNTS = {"necrosis": 101, "": 116, "non_plant": 246, "difficult_plant": 186}
BATCH = 128
REPS = 5000
SEED = 0

# Key, slice, statistic. The empty-arm healthy diagnostic has no §6 limit.
LIMITS = [
    ("necrosis.min_recall", "necrosis", "recall"),
    ("non_plant.max_accepted_as_plant", "non_plant", "accepted_as_plant"),
    ("difficult_plant.max_false_reject", "difficult_plant", "false_reject"),
    ("difficult_plant.max_false_fire", "difficult_plant", "false_fire"),
    ("OOD_MAX_HEALTHY_FALSE_FIRE", "healthy_all", "false_fire"),
]
DEFINITIONS = (
    "Every rate uses all rows in its slice. Necrosis recall counts leaf_scorch_underwatering. "
    "Healthy false fire counts any disease (all labels except healthy and not_a_plant). "
    "healthy_all includes difficult_plant and healthy_empty (empty arm). "
    "Acceptance on any arm counts a plant label, healthy or disease. "
    "Difficult-plant false rejection counts a rejection. The head rejects only not_a_plant."
)
SERVED = (
    "Served rates use the final pipeline verdict on the 1024 px upload. Only answered plant labels "
    "can be hits, false fires or acceptances. Rejection means natural not_a_plant or OOD. "
    "Other abstentions, including image_quality, are neither accepted nor rejected and remain "
    "in each denominator. JSON breaks out each abstention reason."
)
RECOMMENDATION = (
    "Prefer A for an initial alarm. At 101 scorch and 116 empty-arm healthy families, "
    "5 pp is only 5 to 6 photos and can overreact to noise. At 246 non-plants, 186 difficult "
    "plants and 302 healthy overall, A can catch smaller increases in rare errors. "
    "Wide intervals can miss regressions and zero observed errors give zero bootstrap slack. "
    "Review paired differences and repeat seeds before enforcement."
)


@dataclass(frozen=True)
class Row:
    path: Path
    arm: str
    species: str
    kind: str
    family: str


def read_rows(root: Path, limit: int | None):
    manifests = list(root.rglob("manifest_arms.csv")) or list(root.rglob("manifest.csv"))
    if len(manifests) != 1:
        raise ValueError("Expected one v3 manifest under --benchmark")
    manifest = manifests[0]
    root = manifest.parent
    by_path = {}
    families = set()
    with manifest.open(newline="", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        required = {"filename", "class", "arm", "species", "negative_kind", "capture_family_id"}
        if not required.issubset(reader.fieldnames or []):
            raise ValueError("Incomplete v3 manifest columns")
        for line, item in enumerate(reader, 2):
            key = PurePosixPath(item["filename"].strip().replace("\\", "/"))
            arm, label = item["arm"], item["class"].strip()
            path = root / key
            if (
                key.is_absolute()
                or ".." in key.parts
                or len(key.parts) < 2
                or key.parts[0] != label
                or ARM_CLASS.get(arm) != label
                or path in by_path
                or not path.resolve().is_relative_to(root.resolve())
            ):
                raise ValueError(f"Unsafe, duplicate or inconsistent class/path/arm on manifest line {line}")
            family = (item["capture_family_id"] or "").strip()
            if family.lower() in {"", "none", "nan", "null", "na", "n/a"} or family in families:
                raise ValueError(f"Missing or repeated capture_family_id on manifest line {line}")
            families.add(family)
            by_path[path] = Row(
                path, arm, item["species"] or "?", item["negative_kind"] or "unspecified", family
            )

    paths, _, stats = paired_eval.collect_eval_items(root, sorted(set(ARM_CLASS.values())), None, None)
    if not paths or stats["dropped_unknown_class"] or set(paths) != set(by_path):
        raise ValueError("v3 images and manifest paths must match one-to-one")
    # ImageFolder walks sorted classes, then sorted directories, then sorted
    # filenames in each directory. Batch membership matters for dynamic INT8.
    paths.sort(key=lambda p: (p.parent.as_posix(), p.name))
    counts = Counter(r.arm for r in by_path.values())
    if limit is None and counts != V3_COUNTS:
        raise ValueError(f"Expected published v3 counts {V3_COUNTS}, got {dict(counts)}")
    if limit is not None:
        arms = [list(ARM_CLASS).index(by_path[p].arm) for p in paths]
        paths, _ = paired_eval._stratified_limit(paths, arms, limit)
    return [by_path[p] for p in paths], hashlib.sha256(manifest.read_bytes()).hexdigest()


def eval_tensor(path: Path, model: DiseaseClassifier) -> np.ndarray:
    """Pillow equivalent of make_eval_loader. No EXIF transpose or upload resize."""
    side = model.img_size
    short = int(side * model.eval_resize_ratio)
    with Image.open(path) as src:
        im = src.convert("RGB")
    w, h = im.size
    # torchvision truncates the long side and rounds half offsets to even.
    # DiseaseClassifier._aspect_preserving_square rounds then floors instead.
    size = (short, int(short * h / w)) if w <= h else (int(short * w / h), short)
    im = im.resize(size, Image.Resampling.BILINEAR)
    x, y = (round((v - side) / 2) for v in size)
    rgb = np.asarray(im.crop((x, y, x + side, y + side)), dtype=np.float32) / 255.0
    return ((rgb - model.norm_mean) / model.norm_std).transpose(2, 0, 1)


def predict_head(graph: Path, paths: list[Path], label: str):
    """Reuse the bound loader, but match §6 _collect_logits / _ort_logits exactly."""
    model = DiseaseClassifier(graph, exact_model_path=True)
    names = list(model.CLASS_NAMES)
    if not set(ARM_CLASS.values()).issubset(names) or len(set(names)) != len(names):
        raise ValueError("Missing or duplicate head classes for v3")
    info = dict(
        class_names=names,
        img_size=model.img_size,
        eval_resize_ratio=model.eval_resize_ratio,
        tta=model.tta,
        model_family=model.model_family,
        vote=asdict(Vote.from_metadata(model.meta.get("inference", {}))),
    )
    session, key = model._onnx_session, model._onnx_input_name
    preds = []
    for start in range(0, len(paths), BATCH):
        batch = paths[start : start + BATCH]
        x = np.empty((len(batch), 3, model.img_size, model.img_size), dtype=np.float32)
        for i, path in enumerate(batch):
            x[i] = eval_tensor(path, model)
        logits = session.run(None, {key: x})[0]
        if model.tta == "hflip":
            # Never fuse the two views. A 2N batch changes dynamic quantization.
            flipped = session.run(None, {key: model._hflip(x)})[0]
            logits = (logits + flipped) * 0.5
        if logits.shape != (len(batch), len(names)) or not np.isfinite(logits).all():
            raise ValueError(f"{label} returned invalid logits")
        preds.extend(names[i] for i in logits.argmax(1))
        print(f"  [{label}] head {len(preds)}/{len(paths)}", flush=True)
    return preds, info


def score(bundles, rows, served):
    paths = [r.path for r in rows]
    metadata, predictions = {}, {"head": {}}
    if served:
        predictions["served"] = {}
    for label, root in bundles.items():
        binding = paired_eval._load_bundle_binding(root)
        graph = binding.pop("classifier_path")
        start = time.monotonic()
        head, info = predict_head(graph, paths, label)
        if metadata:
            paired_eval._shared_class_names(next(iter(metadata.values()))["class_names"], info["class_names"])
        metadata[label] = {**binding, **info, "head_seconds": time.monotonic() - start}
        predictions["head"][label] = (head, [None] * len(paths))
        if served:
            start = time.monotonic()
            reasons = []
            preds = paired_eval.predict_served(
                root,
                paths,
                label,
                graph,
                reasons=reasons,
                upload_max_side=DEFAULT_UPLOAD_MAX_SIDE,
            )
            if set(preds) - set(info["class_names"]) - {paired_eval.ABSTAIN_SENTINEL}:
                raise ValueError(f"{label} returned an unknown class")
            predictions["served"][label] = (preds, reasons)
            metadata[label]["served_seconds"] = time.monotonic() - start
    return metadata, predictions


def events(preds, reasons, served, causes):
    pred, reason = np.asarray(preds), np.asarray([r or "" for r in reasons])
    if len(pred) != len(reason) or np.any((pred == paired_eval.ABSTAIN_SENTINEL) & (reason == "")):
        raise ValueError("Missing or misaligned abstention reasons")
    answered = (reason == "") & (pred != NAP)
    rejected = (reason == "ood") | (reason == NAP) | ((reason == "") & (pred == NAP))
    result = {
        "recall": answered & (pred == SCORCH),
        "false_fire": answered & (pred != HEALTHY),
        "accepted_as_plant": answered,
        "false_reject": rejected,
    }
    if served:
        result.update(rejected=rejected, other_abstention=~(answered | rejected))
        for cause in causes:
            result["reason/" + cause] = reason == cause
    return result


def slices(rows):
    groups = defaultdict(list)
    for i, r in enumerate(rows):
        arm = r.arm or "healthy_empty"
        groups[arm].append(i)
        groups[f"{arm}/species/{r.species}"].append(i)
        if r.arm in ("non_plant", "difficult_plant"):
            groups[f"{arm}/negative_kind/{r.kind}"].append(i)
        if ARM_CLASS[r.arm] == HEALTHY:
            groups["healthy_all"].append(i)
            groups[f"healthy_all/species/{r.species}"].append(i)
    return groups


def summarize(rows, predictions, smoke):
    """One family weight matrix per slice, shared across modes, metrics and models."""
    causes = sorted(
        {NAP, "ood", "image_quality"}
        | {r for _, reasons in predictions.get("served", {}).values() for r in reasons if r}
    )
    flags = {
        mode: {k: events(*v, mode == "served", causes) for k, v in models.items()}
        for mode, models in predictions.items()
    }
    report = {mode: {} for mode in flags}
    for name, idx in slices(rows).items():
        subset = [rows[i] for i in idx]
        weights = None if smoke else ood_compare.family_weights(subset, REPS, SEED)
        arm = name.split("/")[0]
        for mode, models in flags.items():
            metrics = {}
            report[mode][name] = dict(n=len(idx), families=len({r.family for r in subset}), metrics=metrics)
            keys = {
                "necrosis": ["recall"],
                "healthy_empty": ["false_fire"],
                "healthy_all": ["false_fire"],
                "non_plant": [],
                "difficult_plant": ["false_reject", "false_fire"],
            }[arm]
            if mode == "served":
                keys += [
                    "accepted_as_plant",
                    "rejected",
                    "other_abstention",
                    *("reason/" + c for c in causes),
                ]
            elif arm == "non_plant":
                keys.append("accepted_as_plant")
            for key in keys:
                values = {label: data[key][idx].astype(int) for label, data in models.items()}
                if len(values) == 2:
                    first, second = values.values()
                    values["delta"] = second - first
                metrics[key] = {}
                for label, vector in values.items():
                    count = int(vector.sum())
                    entry = dict(count=count, point=count / len(idx))
                    if weights is not None:
                        # Suppress floating summation noise at exact cent boundaries.
                        _, lo, hi = ood_compare.interval(weights @ vector)
                        entry["ci95"] = [round(lo, 12), round(hi, 12)]
                    metrics[key][label] = entry
    return report


def proposals(head, incumbent):
    result = {}
    for key, arm, stat in LIMITS:
        metric = head[arm]["metrics"][stat][incumbent]
        minimum = stat == "recall"
        bound = Decimal(str(metric["ci95"][0 if minimum else 1]))
        a = bound.quantize(Decimal("0.01"), rounding=ROUND_FLOOR if minimum else ROUND_CEILING)
        b = metric["point"] + (-0.05 if minimum else 0.05)
        result[key] = dict(A=float(a), B=min(1.0, max(0.0, b)))
    return result


def markdown(report):
    labels = list(report["bundles"])
    if len(labels) == 2:
        labels.append("delta")
    lines = [
        "# OOD benchmark v3",
        "",
        *report["definitions"],
        "",
        "JSON includes the breakdowns by species and negative kind.",
        "",
    ]
    if report["smoke"]:
        lines += ["**Smoke test only.** Batches may differ. No intervals or floor proposals.", ""]
    else:
        lines += [
            f"{REPS} capture-family draws per slice. Brackets give 95% percentile intervals. "
            "Small or constant slices can have degenerate intervals.",
            "",
        ]
    if "delta" in labels:
        lines += [f"Paired delta = {labels[1]} minus {labels[0]}.", ""]

    def fmt(entry):
        value = f"{entry['point']:.3f}"
        if "ci95" in entry:
            lo, hi = entry["ci95"]
            value += f" [{lo:.3f}, {hi:.3f}]"
        return value

    for mode, summary in report["results"].items():
        lines += [
            f"## {mode}",
            "",
            "| Slice | n | Rate | " + " | ".join(labels) + " |",
            "|---|---:|---|" + "---:|" * len(labels),
        ]
        for arm, group in summary.items():
            if "/" in arm:
                continue
            for key, estimates in group["metrics"].items():
                if key.startswith("reason/") or (arm == "difficult_plant" and key == "rejected"):
                    continue
                cells = " | ".join(fmt(estimates[k]) for k in labels)
                lines.append(f"| {arm} | {group['n']} | {key} | {cells} |")
        lines.append("")
    if not report["smoke"]:
        lines += [
            f"## §6 head limits for {labels[0]}",
            "",
            "A rounds the lenient interval endpoint outward to 0.01. B allows 5 pp, clipped to [0, 1].",
            "Use JSON for full precision.",
            "",
            "| Limit | A | B |",
            "|---|---:|---:|",
        ]
        for key, values in report["floors"].items():
            lines.append(f"| {key} | {values['A']:.2f} | {values['B']:.5f} |")
        lines += ["", RECOMMENDATION, ""]
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--bundle", action="append", required=True, metavar="NAME=DIR")
    parser.add_argument("--benchmark", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True, help="report.json (also writes report.md)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--served", action="store_true", default=True, help="score both paths (default)")
    mode.add_argument("--head-only", dest="served", action="store_false")
    parser.add_argument("--threads", type=int, default=4, help="ORT intra-op threads per session")
    parser.add_argument("--limit", type=int, help="smoke only, round robin by arm")
    args = parser.parse_args(argv)
    if args.threads <= 0 or (args.limit is not None and args.limit <= 0):
        parser.error("--threads and --limit must be positive")
    if len(args.bundle) > 2 or args.out.suffix != ".json":
        parser.error("Use one or two bundles and a .json output")
    bundles = {}
    for arg in args.bundle:
        label, _, directory = arg.partition("=")
        if not directory or not re.fullmatch(r"[\w.-]+", label) or label in bundles or label == "delta":
            parser.error("Expected unique NAME=DIR (delta is reserved)")
        bundles[label] = Path(directory)
    os.environ["ONNX_INTRA_OP_THREADS"] = str(args.threads)
    if onnx_intra_op_threads() != args.threads:
        parser.error("server configuration overrides --threads")
    smoke = args.limit is not None
    if smoke:
        print("Smoke test only. Refusing intervals and floor proposals.")
    rows, digest = read_rows(args.benchmark, args.limit)
    import onnxruntime

    metadata, predictions = score(bundles, rows, args.served)
    results = summarize(rows, predictions, smoke)
    incumbent = next(iter(bundles))
    report = dict(
        smoke=smoke,
        n=len(rows),
        manifest_sha256=digest,
        incumbent=incumbent,
        versions=dict(onnxruntime=onnxruntime.__version__, pillow=PIL.__version__, numpy=np.__version__),
        threads=args.threads,
        head_batch=BATCH,
        bundles=metadata,
        definitions=[DEFINITIONS],
        results=results,
    )
    if len(bundles) == 2:
        report["delta"] = f"{list(bundles)[1]} minus {incumbent}"
    if args.served:
        report["upload_max_side"] = DEFAULT_UPLOAD_MAX_SIDE
        report["definitions"].append(SERVED)
    if not smoke:
        report["bootstrap"] = dict(
            unit="capture_family_id", reps=REPS, seed=SEED, method="percentile", level=0.95
        )
        report["floors"] = proposals(results["head"], incumbent)
        report["rules"] = dict(
            A="95% lenient bound rounded outward to 0.01",
            B="5 pp slack clipped to [0,1]",
            recommendation=RECOMMENDATION,
        )
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    summary = args.out.with_suffix(".md")
    summary.write_text(markdown(report), encoding="utf-8")
    print(f"Wrote {args.out} and {summary}")


if __name__ == "__main__":
    main()
