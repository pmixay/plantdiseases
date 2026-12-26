#!/usr/bin/env python3
"""Private CPU experiment. Run screen, then full --only NAME ... on the same inputs."""

import argparse
import ast
import hashlib
import json
import multiprocessing
import os
import shutil
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import onnx
import onnxruntime as ort
from onnxruntime.quantization import QuantType, quantize_dynamic
from PIL import Image

HERE = Path(__file__).resolve().parent
SERVER = HERE / "server" if (HERE / "server").is_dir() else HERE.parents[3] / "server"
sys.path.insert(0, str(SERVER))
from bundle import verify_bundle
from classifier import DiseaseClassifier
from pipeline import PlantDiseasePipeline

RECIPES = (
    "mlp",
    "smooth",
    "trunk",
    "smooth-trunk",
    "smooth-mixed",
    "qdq",
    "weight",
    "packed",
    "activation",
    "fp16",
)
CONTROLS = ("fp32", "dynamic")
MODULES = ("bundle", "classifier", "config", "conformal", "detector", "ood", "pipeline")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def read(path):
    return json.loads(path.read_text())


def write(path, value):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(value, indent=2, allow_nan=False) + "\n")
    tmp.replace(path)


def notebook_source():
    """Package only the shared §6 definitions. Never execute a training cell."""
    if (HERE / "section6.py").exists():
        return (HERE / "section6.py").read_text()
    text = subprocess.check_output(
        [sys.executable, HERE / "nbtool.py", "section", "6"], cwd=SERVER, text=True
    )
    text = text[text.index("# §6 — DINOv2 export") :].split("\n" + "=" * 72)[0]
    wanted = {
        "_S6CpuSession",
        "_ort_session",
        "_ort_logits",
        "_paired_bootstrap_f1",
        "_served_load",
        "_frontier_candidate",
    }
    definitions = {
        n.name: n for n in ast.parse(text).body if isinstance(n, (ast.FunctionDef, ast.ClassDef))
    }
    return (
        "\n\n".join(
            ast.get_source_segment(text, definitions[name]) for name in sorted(wanted)
        )
        + "\n"
    )


def notebook(names, seed):
    disease = [i for i, n in enumerate(names) if n not in ("healthy", "not_a_plant")]

    def disease_f1(y, pred):
        # sklearn macro-F1 with explicit labels and zero_division=0, including
        # absent classes and false positives on either non-disease class.
        den = np.bincount(y, minlength=len(names)) + np.bincount(
            pred, minlength=len(names)
        )
        tp = np.bincount(y[y == pred], minlength=len(names))
        return float(
            np.divide(2 * tp, den, out=np.zeros(len(names)), where=den > 0)[
                disease
            ].mean()
        )

    scope = {
        "np": np,
        "onnx": onnx,
        "ort": ort,
        "PILImage": Image,
        "Path": Path,
        "SEED": seed,
        "SERVED_UPLOAD_MAX_SIDE": 1024,
        "USE_TTA_HFLIP": True,
        "_disease_f1": disease_f1,
        "QuantType": QuantType,
        "quantize_dynamic": quantize_dynamic,
    }
    exec(notebook_source(), scope)  # noqa: S102 - trusted local §6 definitions only
    return SimpleNamespace(**scope)


def compare(nb, y, pred, baseline):
    paired = nb._paired_bootstrap_f1(y, pred, baseline)
    f1 = nb._disease_f1(y, pred)
    drift = nb._disease_f1(y, baseline) - f1
    fail = drift > 0.05 or (paired["significant"] and paired["diff_point"] < 0)
    return {
        "f1": f1,
        "drift": drift,
        "paired_bootstrap": paired,
        "rule": "FAIL" if fail else "WARN" if drift > 0.02 else "PASS",
    }


def rows(root, names):
    # ImageFolder orders class directories, then os.walk tuples, then filenames.
    require(
        root.is_dir() and not root.is_symlink(), "Missing or linked split " + root.name
    )
    result = []
    for folder in sorted(root.iterdir()):
        if not folder.is_dir():
            continue
        label = names.index(folder.name)
        for directory, dirs, files in sorted(os.walk(folder)):
            base = Path(directory)
            require(
                not base.is_symlink()
                and not any((base / d).is_symlink() for d in dirs),
                "Linked image directories",
            )
            for file in sorted(files):
                path = base / file
                if path.suffix.lower() in {
                    ".jpg",
                    ".jpeg",
                    ".png",
                    ".ppm",
                    ".bmp",
                    ".pgm",
                    ".tif",
                    ".tiff",
                    ".webp",
                }:
                    require(not path.is_symlink(), "Linked image")
                    result.append((path, label))
    require(result, "Empty split " + root.name)
    return result


def transform(path, meta):
    side = meta["training"]["img_size"]
    short = int(side * meta["training"]["eval_resize_ratio"])
    with Image.open(path) as im:
        w, h = im.size
        size = tuple(int(short * v / min(w, h)) for v in (w, h))
        left, top = (round((v - side) / 2) for v in size)
        resized = im.convert("RGB").resize(size, Image.Resampling.BILINEAR)
    rgb = np.asarray(
        resized.crop((left, top, left + side, top + side)), np.float32
    ) / np.float32(255)
    mean, std = (
        np.asarray(meta["inference"]["normalize_" + k], np.float32)
        for k in ("mean", "std")
    )
    return ((rgb - mean) / std).transpose(2, 0, 1)


def prune_snapshot(val, splits, card):
    """Read-only §3 replay on the two mutable slices of a §2 snapshot."""
    manifest = val.parents[2] / "manifest.json"
    expected = card["data_manifest"]["corpus_snapshot"]["digest"]
    require(
        expected and manifest.is_file() and read(manifest)["digest"] == expected,
        "Counts differ. Need the matching §2 snapshot or post-§3 classification/val",
    )
    print("Replaying snapshot dedup against train in memory", flush=True)
    # ImageHash.phash defaults. Prefer its exact FFT implementation when
    # available. A minimal CPU venv can evaluate the same DCT-II with NumPy.
    try:
        from scipy.fftpack import dct
    except ImportError:
        k = np.arange(32)
        basis = 2 * np.cos(np.pi * np.outer(k, k + 0.5) / 32)

        def dct(a, axis):
            return basis @ a if axis == 0 else a @ basis.T

    def phash(path):
        with Image.open(path) as im:
            pixels = np.asarray(
                im.convert("RGB")
                .convert("L")
                .resize((32, 32), Image.Resampling.LANCZOS)
            )
        low = dct(dct(pixels, axis=0), axis=1)[:8, :8]
        return int.from_bytes(np.packbits(low > np.median(low)).tobytes(), "big")

    train = [phash(p) for p, _ in rows(val.parent / "train", card["classes"])]
    # Same-class removal then cross-class removal is equivalent to any
    # distance <=6 against train before its later holdout-dependent pruning.
    for key, sample in splits.items():
        seen = {}
        kept = set()
        for path, label in sorted(sample):
            bits = phash(path)
            prior = seen.setdefault(label, [])
            if any((bits ^ b).bit_count() <= 6 for b in prior):
                continue
            prior.append(bits)
            if not any((bits ^ b).bit_count() <= 6 for b in train):
                kept.add(path)
        splits[key] = [row for row in sample if row[0] in kept]


def prepare(a):
    bundle = verify_bundle(a.bundle)
    meta = read(a.bundle / "classes.json")
    card_path = a.bundle / "model_card.json"
    if not card_path.exists():
        card_path = a.bundle / "analysis/model_card.json"
    card = read(card_path)
    names = meta["class_names"]
    ref = card["int8"]
    require(
        bundle.classifier_path.name == "classifier.onnx"
        and not ref["shipped"]
        and ref["quant_mode"] == "dynamic"
        and card["model_family"] == meta["model_family"] == "frontier"
        and card["run_id"] == meta["run_id"]
        and card["classes"] == names
        and {"healthy", "not_a_plant"} < set(names)
        and len(names) == len(set(names))
        and card["img_size"] == meta["training"]["img_size"] == 336
        and ref["tta"] == meta["inference"]["tta"] == "hflip"
        and (ref["warn_drift"], ref["fail_drift"]) == (0.02, 0.05),
        "Need the matching 336 Frontier FP32 fallback bundle and dynamic hflip card",
    )
    splits = {key: rows(a.val / key, names) for key in ("realworld", "temperature_cal")}

    def counts_match():
        return all(
            Counter(names[i] for _, i in sample) == Counter(card[key])
            for key, sample in zip(
                ("val_realworld_counts", "temperature_cal_counts"),
                splits.values(),
                strict=True,
            )
        )

    if not counts_match():
        prune_snapshot(a.val, splits, card)
    require(
        counts_match(),
        "Post-audit counts disagree with card. Supply original data_v2/classification/val",
    )
    real, cal = splits.values()
    require(
        len(real) == ref["paired_bootstrap"]["n"]
        and len(cal) >= 64
        and len(real) >= max(5, a.served),
        "Unexpected split sizes",
    )
    hashes = [[(i, sha(p)) for p, i in sample] for sample in (real, cal)]
    require(
        not {h for _, h in hashes[0]}.intersection(h for _, h in hashes[1]),
        "Calibration overlap",
    )
    cpu = next(
        (
            v.split(":", 1)[1].strip()
            for v in Path("/proc/cpuinfo").read_text().splitlines()
            if v.startswith("model name")
        ),
        "unknown",
    )
    info = {
        "bundle": bundle.manifest_sha256,
        "card": sha(card_path),
        "run": card["run_id"],
        "seed": card["seed"],
        "n": len(real),
        "calibration_n": len(cal),
        "screen_n": min(len(real), 128),
        "served_n": a.served,
        "inputs": hashlib.sha256(json.dumps(hashes).encode()).hexdigest(),
        "code": sha(Path(__file__)),
        "notebook": hashlib.sha256(notebook_source().encode()).hexdigest(),
        "server": {name: sha(SERVER / (name + ".py")) for name in MODULES},
        "cpu": cpu,
        "cpus": len(os.sched_getaffinity(0)),
        "ort": ort.__version__,
        "onnx": onnx.__version__,
        "numpy": np.__version__,
        "pillow": Image.__version__,
        "repeats": a.repeats,
    }
    return info, meta, ref, real, cal


class Calibration:
    def __init__(self, cal, meta):
        self.rows, self.meta = cal, meta

    def __len__(self):
        return len(self.rows)

    def __getitem__(self, index):
        path, y = self.rows[index]
        return transform(path, self.meta), y


def build(nb, a, tag, meta, cal, work):
    src = a.bundle / "classifier.onnx"
    dest = work / "classifier_int8.onnx"
    if tag == "fp32":
        return src, {}
    if tag == "dynamic":
        # ORT can write adjacent shape-inference files. Keep them out of models/.
        with tempfile.TemporaryDirectory(dir=work) as tmp:
            source = Path(tmp) / "source.onnx"
            shutil.copyfile(src, source)
            quantize_dynamic(source, dest, weight_type=QuantType.QInt8)
        return dest, {}
    details = nb._frontier_candidate(src, dest, tag, Calibration(cal, meta), True)
    return dest, details


def timings(nb, path, sample, meta, repeats):
    x = np.ascontiguousarray([transform(p, meta) for p, _ in sample[:5]])
    batches = {1: x[:1], 10: np.concatenate((x, x[..., ::-1]))}
    result = {}
    for threads in (1, 4):
        sess = nb._ort_session(path, threads=threads)
        for size, data in batches.items():
            elapsed = []
            for _ in range(repeats + 1):
                start = time.perf_counter_ns()
                values = sess.run(None, {"input": data})
                elapsed.append((time.perf_counter_ns() - start) / 1e6)
                require(
                    all(np.isfinite(v).all() for v in values), "Nonfinite benchmark"
                )
            result[f"t{threads}_b{size}"] = float(np.median(elapsed[1:]))
        del sess
    return result


def served(nb, a, tag, path, sample, names):
    # Load and verify the actual FP32 serving stack. Substitute only the
    # classifier session for a diagnostic with frozen FP32 calibration.
    pipe = PlantDiseasePipeline(
        a.bundle / "detector.onnx",
        a.bundle / "classifier.onnx",
        require_bundle_manifest=True,
    )
    if tag != "fp32":
        (path.parent / "classes.json").write_bytes(
            (a.bundle / "classes.json").read_bytes()
        )
        pipe.classifier = DiseaseClassifier(path, exact_model_path=True)
    values = []
    crops = 0
    for p, _ in sample[: a.served]:
        res = pipe.analyze(nb._served_load(p))
        if not res["all_probs"]:
            require(
                res["abstention_reason"] == "image_quality",
                "Unexpected empty prediction",
            )
            continue
        crops += int(bool(res["detection"]["regions"]))
        values.append([float(res["abstained"]), *[res["all_probs"][k] for k in names]])
    require(values and np.isfinite(values).all(), "No finite served sample")
    values = np.asarray(values)
    baseline = a.out / "fp32" / "served.npy"
    if tag == "fp32":
        np.save(baseline, values)
    ref = np.load(baseline, allow_pickle=False)
    require(ref.shape == values.shape, "Different blur exclusions")
    p, q = values[:, 1:], ref[:, 1:]
    return {
        "n": len(values),
        "blurred": a.served - len(values),
        "with_detection": crops,
        "top1": float(np.mean(p.argmax(1) == q.argmax(1))),
        "max_abs": float(np.max(np.abs(p - q))),
        "abstention_changes": int(np.sum(values[:, 0] != ref[:, 0])),
    }


def predict(nb, graph, sample, meta, cache):
    # A checkpoint is a prefix of whole notebook batches. A partial batch
    # would change dynamic quantization, so never resume inside a batch.
    pred = read(cache) if cache.exists() else []
    require(
        len(pred) <= len(sample) and (len(pred) == len(sample) or len(pred) % 128 == 0),
        "Invalid prediction checkpoint",
    )
    if len(pred) < len(sample):
        sess = nb._ort_session(graph, threads=4)
        require(
            [v.name for v in sess.get_outputs()] == ["logits", "embedding"],
            "Unexpected outputs",
        )
        for i in range(len(pred), len(sample), 128):
            batch = sample[i : i + 128]
            x = np.ascontiguousarray([transform(p, meta) for p, _ in batch])
            logits = nb._ort_logits(sess, x)
            require(
                logits.shape == (len(batch), len(meta["class_names"]))
                and np.isfinite(logits).all(),
                "Invalid logits",
            )
            pred.extend(logits.argmax(1).tolist())
            write(cache, pred)
            print(cache.parent.name, "rows", len(pred), "/", len(sample), flush=True)
    return np.asarray(pred)


def worker(a, tag, info, meta, real, cal):
    nb = notebook(meta["class_names"], info["seed"])
    work = a.out / tag
    work.mkdir(exist_ok=True)
    record = work / "measurement.json"
    graph = (
        a.bundle / "classifier.onnx" if tag == "fp32" else work / "classifier_int8.onnx"
    )
    sample = [real[i] for i in np.random.default_rng(336).permutation(len(real))]
    if record.exists():
        metrics = read(record)
        require(sha(graph) == metrics["sha256"], "Cached graph changed")
    else:
        start = time.monotonic()
        graph, details = build(nb, a, tag, meta, cal, work)
        metrics = {
            "build_s": time.monotonic() - start,
            "bytes": graph.stat().st_size,
            "sha256": sha(graph),
            "construction": details,
        }
        print(tag, "built", metrics["bytes"], "bytes", flush=True)
        start = time.monotonic()
        metrics["median_ms"] = timings(nb, graph, sample, meta, a.repeats)
        metrics["timing_s"] = time.monotonic() - start
        start = time.monotonic()
        metrics["served"] = served(nb, a, tag, graph, sample, meta["class_names"])
        metrics["served_s"] = time.monotonic() - start
        if tag == "fp32":
            metrics["served_sha"] = sha(work / "served.npy")
        write(record, metrics)
    start = time.monotonic()
    panel = real if a.stage == "full" else sample[:128]
    cache = a.stage + ".private.json"
    pred = predict(nb, graph, panel, meta, work / cache)
    baseline = np.asarray(read(a.out / "fp32" / cache))
    score = compare(nb, np.array([i for _, i in panel]), pred, baseline)
    score.update(last_eval_s=time.monotonic() - start, prediction_sha=sha(work / cache))
    write(work / (a.stage + ".json"), dict(**metrics, **score))


def check_replay(results, ref):
    if "fp32" not in results:
        return "pending"
    if not np.isclose(results["fp32"]["f1"], ref["f1_fp32"], rtol=0, atol=1e-6):
        return "FP32 mismatch"
    if "dynamic" not in results:
        return "FP32 matched"
    dynamic = results["dynamic"]
    if not np.isclose(dynamic["f1"], ref["f1_int8"], rtol=0, atol=1e-6) or any(
        not np.isclose(
            dynamic["paired_bootstrap"][key],
            ref["paired_bootstrap"][key],
            rtol=0,
            atol=1e-6,
        )
        for key in (
            "diff_point",
            "diff_ci_low",
            "diff_ci_high",
            "n_boot",
            "n",
            "significant",
        )
    ):
        return "dynamic mismatch"
    return "matched"


def report(out, state, ref):
    replay = state["replay"] = check_replay(state["full"], ref)
    info = state["info"]
    lines = [
        "# Frontier CPU measurement",
        "",
        f"Full card replay **{replay}**. Screen n={info['screen_n']}, full n={info['n']}.",
        "Disease macro-F1 with paired 95% CI for candidate minus FP32. Drift has opposite sign.",
        "Frozen FP32 serving calibration. Top-1 and max probability change exclude blur.",
        "Median ms per call, one warmup. t = threads, b = physical batch.",
        "",
    ]
    for stage in ("screen", "full"):
        lines += [
            "## " + stage.title(),
            "",
            "|Graph|F1|Drift|95% CI|Drift rule|Served n|Top-1|max Δp|MB|1t b1|1t b10|4t b1|4t b10|",
            "|---|" + "---:|" * 12,
        ]
        for tag, r in state[stage].items():
            pair, s = r["paired_bootstrap"], r["served"]
            rule = "reference" if tag == "fp32" else r["rule"]
            if stage == "screen":
                rule = "subset " + rule
            elif replay != "matched":
                rule = "withheld"
            if tag in ("activation", "fp16"):
                rule += " (diagnostic)"
            r["verdict"] = rule
            times = "|".join(
                f"{r['median_ms'][f't{t}_b{b}']:.1f}" for t in (1, 4) for b in (1, 10)
            )
            lines.append(
                f"|{tag}|{r['f1']:.7f}|{r['drift']:+.5f}|"
                f"[{pair['diff_ci_low']:+.5f},{pair['diff_ci_high']:+.5f}]|{rule}|"
                f"{s['n']}|{s['top1']:.4f}|{s['max_abs']:.6f}|{r['bytes'] / 1e6:.2f}|{times}|"
            )
        lines.append("")
    lines.append("Failed workers (exit codes) " + str(state["errors"]))
    write(out / "results.json", state)
    tmp = out / "report.tmp"
    tmp.write_text("\n".join(lines) + "\n")
    tmp.replace(out / "results.md")


def run(a):
    require(
        a.repeats > 0 and a.served > 0, "Positive repeats and served count required"
    )
    require(
        not a.out.resolve().is_relative_to(a.bundle.resolve())
        and not a.out.resolve().is_relative_to(a.val.parent.resolve()),
        "Use separate scratch",
    )
    info, meta, ref, real, cal = prepare(a)
    a.out.mkdir(parents=True, exist_ok=True)
    previous = a.out / "results.json"
    if previous.exists():
        state = read(previous)
        require(
            state["info"] == info,
            "Different inputs, code, CPU or settings. Use a fresh --out",
        )
    else:
        require(not any(a.out.iterdir()), "Unrecognized scratch directory")
        state = {"info": info, "screen": {}, "full": {}, "errors": {}}
    report(a.out, state, ref)
    results = state[a.stage]
    for tag in dict.fromkeys((*CONTROLS, *a.only)):
        key = a.stage + "/" + tag
        if tag not in results:
            print("Starting", key, flush=True)
            proc = multiprocessing.get_context("spawn").Process(
                target=worker, args=(a, tag, info, meta, real, cal)
            )
            proc.start()
            proc.join()
            if proc.exitcode:
                state["errors"][key] = proc.exitcode
                report(a.out, state, ref)
                if tag in CONTROLS or proc.exitcode < 0:
                    raise SystemExit("Stopped at " + key)
                continue
            state["errors"].pop(key, None)
            results[tag] = read(a.out / tag / (a.stage + ".json"))
            report(a.out, state, ref)
        if tag == "fp32":
            require(
                sha(a.out / tag / (a.stage + ".private.json"))
                == results[tag]["prediction_sha"]
                and sha(a.out / tag / "served.npy") == results[tag]["served_sha"],
                "FP32 cache changed",
            )
        print(key, results[tag]["verdict"], results[tag]["f1"], flush=True)
        if a.stage == "full" and "mismatch" in state["replay"]:
            raise SystemExit(
                "Card replay mismatch. Check splits, graph, decoder and environment"
            )
    if state["errors"]:
        raise SystemExit("Review failed workers in results.md and retry")


def main():
    os.umask(0o077)
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("stage", choices=["screen", "full"])
    cli.add_argument("--bundle", type=Path, required=True)
    cli.add_argument(
        "--val",
        type=Path,
        required=True,
        help="classification/val containing realworld and temperature_cal",
    )
    cli.add_argument("--out", type=Path, required=True)
    cli.add_argument(
        "--only",
        nargs="+",
        choices=("dynamic", *RECIPES),
        help="Always includes FP32 and dynamic controls",
    )
    cli.add_argument("--served", type=int, default=24)
    cli.add_argument("--repeats", type=int, default=3)
    a = cli.parse_args()
    if a.stage == "full" and not a.only:
        cli.error("Specify the screened candidates with --only")
    a.only = a.only or RECIPES
    os.environ["ONNX_INTRA_OP_THREADS"] = "4"
    run(a)


if __name__ == "__main__":
    main()
