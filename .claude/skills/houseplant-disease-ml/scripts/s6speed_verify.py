#!/usr/bin/env python3
"""Read-only CPU replay of a trusted pre-s6speed run against nbtool's new cell14_s6.py.

Run with the training kernel's Python. Only named helper definitions are
executed. No installs, training, export, bundle writes or downloads.
"""
from __future__ import annotations

import argparse
import ast
import hashlib
import inspect
import json
import os
import random
import resource
import subprocess
import sys
import tempfile
import time
from pathlib import Path

if __name__ == "__main__":
    os.nice(15)
    os.environ["CUDA_VISIBLE_DEVICES"] = ""
    for key in ("OMP_NUM_THREADS", "MKL_NUM_THREADS", "OPENBLAS_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
        os.environ[key] = "1"

import numpy as np  # noqa: E402
import onnxruntime as ort  # noqa: E402
from PIL import Image  # noqa: E402


def new_source(path):
    if path:
        return path.read_text()
    sibling = Path(__file__).with_name("cell14_s6.py")
    if sibling.is_file():
        return sibling.read_text()
    root = Path(__file__).resolve().parents[4]
    tool = root / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    with tempfile.TemporaryDirectory() as out:
        subprocess.run([sys.executable, tool, "dump", out], cwd=root, check=True, stdout=subprocess.DEVNULL)
        return (Path(out) / sibling.name).read_text()


def helpers(src, env, names):
    nodes = [n for n in ast.walk(ast.parse(src)) if isinstance(n, (ast.FunctionDef, ast.ClassDef))
             and n.name in names]
    if sorted(n.name for n in nodes) != sorted(names):
        raise ValueError(f"Missing or duplicate notebook helper in {sorted(names)}")
    exec(compile(ast.Module(nodes, []), "<notebook helpers>", "exec"), env)


def environment(src, base, *, new):
    env = base.copy()
    # Replay the pre-change equal vote, including the notebook's _served_stats call.
    env["SERVE_VOTE"] = None
    for n in ast.parse(src).body:
        if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name):
            key = n.targets[0].id
            if key in {"SERVED_PASS_PREFETCH", "SERVED_UPLOAD_MAX_SIDE", "SERVED_GATE_PLANT_CAP",
                       "OOD_KNN_K", "OOD_BANK_CAP"}:
                env[key] = ast.literal_eval(n.value)
    names = {"_served_load", "_served_nms", "_served_letterbox", "_served_detect", "_served_members",
             "_served_classify", "_served_pass", "_served_stats", "_ort_session", "_ort_logits",
             "_ort_forward", "_predict_onnx", "_maxlogit_distribution", "_OnnxModelAdapter",
             "_collect_logits", "_collect_embeddings", "_l2n", "_knn_scores"}
    if new:
        names.update(("_s6_loader", "_realworld_eval_inputs"))
    helpers(src, env, names)
    if ("workers" in inspect.signature(env["_served_pass"]).parameters) != new:
        raise ValueError("Need a pre-change executed.ipynb and the new §6 dump")
    return env


def bound_session(path, threads):
    so = ort.SessionOptions()
    so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    so.intra_op_num_threads = threads
    so.inter_op_num_threads = 1
    return ort.InferenceSession(str(path), sess_options=so, providers=["CPUExecutionProvider"])


def check(a, b, where):
    if isinstance(a, (list, tuple)):
        if len(a) != len(b):
            raise AssertionError(f"{where} length mismatch")
        for i, (x, y) in enumerate(zip(a, b, strict=True)):
            check(x, y, f"{where}[{i}]")
    elif isinstance(a, dict):
        if a.keys() != b.keys():
            raise AssertionError(f"{where} keys differ")
        for k, v in a.items():
            check(v, b[k], f"{where}.{k}")
    elif a is None or b is None:
        if a is not b:
            raise AssertionError(f"{where} missing value")
    else:
        x, y = np.asarray(a), np.asarray(b)
        if x.dtype != y.dtype or x.shape != y.shape or x.tobytes() != y.tobytes():
            raise AssertionError(f"{where} bit mismatch")


def timed(name, f, *args, **kwargs):
    start = time.perf_counter()
    result = f(*args, **kwargs)
    print(f"{name:40s} {time.perf_counter() - start:10.6f} s", flush=True)
    return result


def cache_check(old, new, model, loader, names):
    """Include actual old torch argmax, metric math, sink, and Z1 label scan."""
    dl = loader("realworld")
    sink = []
    before = timed("old drift (selected graph)", old["_predict_onnx"], model, dl)
    after = timed("new drift + retain", new["_predict_onnx"], model, new["_s6_loader"](dl), batch_sink=sink)
    check(before, after, "drift")
    sess = new["_ort_session"](model)
    nap = new["NAP_CLASS_IDX"]
    for field in ("exclude_class", "only_class"):
        kw = {field: nap}
        a = timed("old MaxLogit " + field, old["_maxlogit_distribution"], sess, dl, **kw)
        b = timed("new MaxLogit " + field, new["_maxlogit_distribution"], sess, dl, batches=sink, **kw)
        check(a, b, field)

    def evaluate(env, *inputs):
        z = []
        metrics = env["evaluate"](*inputs, names, "cpu", "final val_realworld", logit_sink=z)
        return metrics, z

    a = timed("old evaluate", evaluate, old, old["_OnnxModelAdapter"](sess), dl)
    b = timed("new evaluate", evaluate, new, *new["_realworld_eval_inputs"](None, dl, sink))
    check(a, b, "realworld")
    labels = timed("old Z1 labels", lambda: np.concatenate([y.numpy() for _, y in dl]))
    check(labels, timed("new Z1 labels", lambda: after[0]), "Z1")

    for split in ("temperature_cal", "conformal_cal"):
        dl = loader(split)
        z, y = timed("old logits " + split, old["_collect_logits"], sess, dl)
        e, ey = timed("old embeddings " + split, old["_collect_embeddings"], sess, dl)
        fast = timed("new logits + embeddings " + split, new["_collect_logits"], sess,
                     new["_s6_loader"](dl), with_embeddings=True)
        check((z, y, e), fast, split)
        if e is not None:
            check(ey, fast[1], split + " embedding labels")
    print("Classifier replay bitwise OK", flush=True)
    # Last split is conformal_cal. Full replay recovers the notebook's float32
    # bank before its float16 storage conversion. A smoke run uses a sample bank.
    if e is not None and new["has_bank"]:
        bank = e[y != nap]
        cap = new["OOD_BANK_CAP"]
        if len(bank) > cap:
            bank = bank[np.random.RandomState(new["SEED"] + 11).choice(len(bank), cap, replace=False)]
        if len(bank):
            return new["_l2n"](bank)
        raise ValueError("No plant in sampled conformal batches. Use --batches 0.")
    return None


def sample(rows, n):
    if not n or n >= len(rows):
        return rows
    return [rows[i] for i in np.linspace(0, len(rows) - 1, n, dtype=int)]


def served_check(old, new, groups, workers, *, stats):
    """Keep only digests of the reference arrays, indexed by input position."""
    ref = []
    reference_stats = []
    total = sum(map(len, groups))
    if not total:
        raise ValueError("Empty served sample")
    for w in [None, *workers]:
        env = old if w is None else new
        env["_served_workers"] = w
        original = env["_served_pass"]
        start = time.perf_counter()
        count = 0

        def checked(*args, original=original, w=w, **kw):
            nonlocal count
            for row in original(*args, **kw):
                signature = {}
                for k, value in row.items():
                    arr = np.asarray(value)
                    signature[k] = None if value is None else (
                        arr.dtype.str, arr.shape, hashlib.sha256(arr.tobytes()).digest())
                if w is None:
                    ref.append(signature)
                elif count >= len(ref) or ref[count] != signature:
                    fields = [k for k, v in signature.items() if count >= len(ref) or ref[count].get(k) != v]
                    raise AssertionError(f"workers={w} row={count} bit mismatch {fields}")
                count += 1
                yield row

        env["_served_pass"] = checked
        try:
            if stats:
                rows = [env["_served_stats"](group) for group in groups]
                if w is None:
                    reference_stats = rows
                else:
                    check(reference_stats, rows, "served_stats")
            else:
                for _ in checked(groups[0], env["_det_sess"], env["eval_sess"], env["_srv_tx"],
                                 env["T_val"], **({} if w is None else {"workers": w})):
                    pass
        finally:
            env["_served_pass"] = original
        if count != total:
            raise AssertionError(f"Scored {count} of {total} photos")
        secs = time.perf_counter() - start
        label = "old" if w is None else f"new w={w} bitwise OK"
        print(f"{'served_stats' if stats else 'realworld':14s} {label:22s} "
              f"{count:5d} photos {secs:9.3f} s {count / secs:8.3f} photos/s", flush=True)


def artifact(root, manifest, role):
    spec = manifest["artifacts"][role]
    path = (root / spec["path"]).resolve()
    if path.parent != root.resolve():
        raise ValueError(f"Unexpected {role} location")
    sha = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            sha.update(chunk)
    if sha.hexdigest() != spec["sha256"] or path.stat().st_size != spec["size_bytes"]:
        raise ValueError(f"{role} does not match bundle manifest")
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    parser.add_argument("--cell", type=Path, help="new nbtool dump (default sibling or checkout)")
    parser.add_argument("--n", type=int, default=32, help="photos per served split, 0 for all")
    parser.add_argument("--batches", type=int, default=1, help="intact 128-row batches per split, 0 for all")
    parser.add_argument("--workers", type=int, choices=range(1, 5), nargs="+", default=[1, 2, 4])
    parser.add_argument("--threads", type=int, choices=range(1, 5), default=2, help="ORT intra-op cap")
    parser.add_argument("--notebook-pools", action="store_true", help="idle box only, original ORT pool sizes")
    args = parser.parse_args()
    if min(args.n, args.batches) < 0:
        parser.error("Use nonnegative sample sizes")

    import torch
    from sklearn.metrics import confusion_matrix, f1_score, precision_score, recall_score
    from torch.utils.data import DataLoader, Subset
    from torchvision import transforms as T
    from torchvision.datasets import ImageFolder

    torch.set_num_threads(1)
    torch.set_num_interop_threads(1)
    root = args.run / "models"
    manifest = json.loads((root / "bundle_manifest.json").read_text())
    model = artifact(root, manifest, "classifier")
    detector = artifact(root, manifest, "detector")
    if model.name != manifest["classifier_selection"]["path"]:
        raise ValueError("Classifier selection mismatch")
    classes = json.loads(artifact(root, manifest, "classes").read_text())
    if "vote" in classes["inference"]:
        raise ValueError("Replay needs a pre-change run with the undeclared equal vote")
    temp = json.loads(artifact(root, manifest, "temperature").read_text())["temperature"]
    seed = json.loads(artifact(root, manifest, "run_manifest").read_text())["seed"]
    card_file = root / "model_card.json"
    if card_file.is_file():
        card = json.loads(card_file.read_text())
        sizes = {k.removesuffix("_counts"): sum((card[k] or {}).values())
                 for k in ("val_indomain_counts", "val_realworld_counts", "val_studio_counts",
                           "holdout_counts", "temperature_cal_counts", "conformal_cal_counts")}
        sizes["ood"] = (card.get("ood_benchmark") or {}).get("nominal_n")
        print("Recorded split sizes", sizes)
        print("Run ORT", card["reproducibility"]["onnxruntime"])
    names = classes["class_names"]
    nap = names.index("not_a_plant")
    contract = manifest["serving_contract"]
    c = contract["classifier"]
    size = c["img_size"]
    tx = T.Compose([T.Resize(int(size * c["eval_resize_ratio"])), T.CenterCrop(size),
                    T.ToTensor(), T.Normalize(c["normalize_mean"], c["normalize_std"])])
    base = dict(np=np, PILImage=Image, ort=ort, torch=torch, DataLoader=DataLoader, device="cpu",
                MP_CONTEXT="fork", SEED=seed, random=random, f1_score=f1_score, recall_score=recall_score,
                precision_score=precision_score, confusion_matrix=confusion_matrix, print=lambda *a: None,
                T_val=temp, _srv_tx=tx, TTA_MODE=c["tta"], USE_TTA_HFLIP=c["tta"] == "hflip",
                SERVED_GATE_CROP=contract["crop"], SERVED_GATE_DETECTOR=contract["detector"],
                NAP_CLASS_IDX=nap, _PLANT_LOGIT_COLS=[i for i in range(len(names)) if i != nap],
                has_bank=classes["ood"]["embedding"] is not None)
    cells = json.loads((args.run / "executed.ipynb").read_text())["cells"]
    code = ["".join(cell["source"]) for cell in cells if cell["cell_type"] == "code"]
    setup = next(s for s in code if "def make_eval_loader(" in s)
    helpers(setup, base, {"_seed_worker", "_loader_kwargs", "evaluate"})
    old = environment(next(s for s in code if "def _served_pass(" in s), base, new=False)
    new = environment(new_source(args.cell), base, new=True)
    del cells, code
    if not args.notebook_pools:
        for env in (old, new):
            env["_ort_session"] = lambda path: bound_session(path, args.threads)
    print(f"CPU ORT {ort.__version__}, threads={'notebook' if args.notebook_pools else args.threads}, "
          f"{model.name}, {c['tta']}, torch {torch.__version__}", flush=True)

    def dataset(split):
        folder = args.run / "data_v2/classification/val" / split
        opts = {"allow_empty": True} if "allow_empty" in inspect.signature(ImageFolder).parameters else {}
        ds = ImageFolder(str(folder), transform=tx, **opts)
        ds.target_transform = {i: names.index(k) for k, i in ds.class_to_idx.items()}.__getitem__
        return ds

    def loader(split):
        ds = dataset(split)
        starts = sample(list(range(0, len(ds), 128)), args.batches)
        indices = [i for start in starts for i in range(start, min(start + 128, len(ds)))]
        print(f"{split} classifier rows {len(indices)}/{len(ds)}", flush=True)
        # Bound the baseline too. Do not fork 12 persistent workers in this probe.
        return DataLoader(Subset(ds, indices), batch_size=128, shuffle=False, num_workers=0)

    bank = cache_check(old, new, model, loader, names)
    sess, det = new["_ort_session"](model), new["_ort_session"](detector)
    for env in (old, new):
        env.update(eval_sess=sess, _det_sess=det, _bn_srv=bank)

    def photos(split):
        ds = dataset(split)
        return [(p, ds.target_transform(y)) for p, y in ds.samples]

    cal = photos("temperature_cal")
    plants = [s for s in cal if s[1] != nap]
    negatives = [s for s in cal if s[1] == nap]
    cap = old["SERVED_GATE_PLANT_CAP"]
    if len(plants) > cap:
        idx = np.random.RandomState(seed + 13).choice(len(plants), cap, replace=False)
        plants = [plants[i] for i in sorted(idx)]
    print(f"Served calibration pool {len(plants)} plants + {len(negatives)} NAP, "
          f"k-NN bank {0 if bank is None else len(bank)}")
    selected = sample(plants + negatives, args.n)
    groups = [[s for s in selected if s[1] != nap], [s for s in selected if s[1] == nap]]
    # Prime both sessions on one photo before comparing elapsed times.
    list(old["_served_pass"](selected[:1], det, sess, tx, temp))
    served_check(old, new, groups, args.workers, stats=True)
    served_check(old, new, [sample(photos("realworld"), args.n)], args.workers, stats=False)
    print(f"PASS. Main process peak RSS {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024:.1f} MiB")


if __name__ == "__main__":
    main()
