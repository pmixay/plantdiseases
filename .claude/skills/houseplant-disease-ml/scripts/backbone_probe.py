#!/usr/bin/env python3
"""backbone_probe: screen a candidate backbone on CPU before spending a GPU run.

Question it answers: on our own photos, do the candidate's frozen features separate
the classes better than the current backbone's? It fits a linear probe on frozen
features with capture-family-grouped cross-validation and compares arms with a
paired family bootstrap.

What it is not: it trains no LoRA, skips the detector and reads whole images, so its
numbers are not comparable with the notebook's ship gate. A clear win here earns a
one-knob GPU run. It is never release evidence.

Setup, in a scratch venv outside the repo (CPU wheels are enough):

    pip install torch --index-url https://download.pytorch.org/whl/cpu
    pip install timm scikit-learn pillow

Data: a folder in the supplement layout (class folders plus manifest.csv with
filename, class, split_hint and optionally capture_family_id).

    backbone_probe.py cache   ROOT WORK               decode every image once (about 0.7 MB each)
    backbone_probe.py extract WORK NAME TIMM_ID [--img 224] [--threads 3]
    backbone_probe.py probe   WORK NAME[:POOL] ...    POOL: cls (default), mean, pooled
    backbone_probe.py compare WORK BASELINE[:POOL]    every probed arm against the baseline

Use `pooled` for models whose own head is not the first token (attention pooling:
SigLIP, PE-core). Run one extraction at a time and keep the probe single-threaded
(OMP_NUM_THREADS=1) while another job runs: BLAS oversubscription cost 3x here.

All rows train the probe; only `eval_ok` rows are scored, each from a fold that never
saw its capture family. Macro-F1 is reported twice: over every disease class present,
and over the classes with at least --min-support scored rows. Read the second: a
class with a handful of rows makes the first swing by several points.
"""
from __future__ import annotations

import argparse
import csv
import json
import sys
import time
from pathlib import Path

import numpy as np

REPO = Path(__file__).resolve().parents[4]
EVAL_RESIZE_RATIO = 1.05          # the notebook's and the server's eval view
CACHE_SIDE = 472                  # covers inputs up to 448 px
C_GRID = (0.01, 0.03, 0.1, 0.3)
SEEDS = (0, 1, 2)
NON_DISEASE = ("healthy", "not_a_plant")


# ── data ────────────────────────────────────────────────────────────────────
def _decode(args):
    path, side = args
    from PIL import Image, ImageOps

    Image.MAX_IMAGE_PIXELS = None
    try:
        im = ImageOps.exif_transpose(Image.open(path)).convert("RGB")
        w, h = im.size
        s = side / min(w, h)
        im = im.resize((max(side, round(w * s)), max(side, round(h * s))), Image.BICUBIC)
        w, h = im.size
        left, top = (w - side) // 2, (h - side) // 2
        return np.asarray(im.crop((left, top, left + side, top + side)), dtype=np.uint8)
    except Exception:  # noqa: BLE001 - an unreadable file is recorded, not fatal
        return None


def cmd_cache(a) -> None:
    from multiprocessing import Pool

    root, work = Path(a.root), Path(a.work)
    work.mkdir(parents=True, exist_ok=True)
    with open(root / "manifest.csv", newline="", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh))
    mm = np.lib.format.open_memmap(
        work / "images.npy", mode="w+", dtype=np.uint8, shape=(len(rows), CACHE_SIDE, CACHE_SIDE, 3))
    jobs = [(str(root / r["filename"]), CACHE_SIDE) for r in rows]
    bad = 0
    with Pool(a.workers) as pool:
        for i, arr in enumerate(pool.imap(_decode, jobs, chunksize=16)):
            rows[i]["bad"] = "1" if arr is None else "0"
            if arr is None:
                bad += 1
            else:
                mm[i] = arr
    mm.flush()
    with open(work / "manifest.csv", "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)
    print(f"cached {len(rows) - bad} images ({bad} unreadable) -> {work / 'images.npy'}")


def _load_rows(work: Path):
    with open(work / "manifest.csv", newline="", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh))
    classes = sorted({r["class"] for r in rows})
    y = np.array([classes.index(r["class"]) for r in rows])
    fam = np.array([(r.get("capture_family_id") or "").strip() or f"row_{i}"
                    for i, r in enumerate(rows)], dtype=object)
    ok = np.array([str(r.get("bad", "0")).strip().lower() not in ("1", "true") for r in rows])
    ev = np.array([r.get("split_hint") == "eval_ok" for r in rows]) & ok
    return classes, y, fam, ok, ev


# ── features ────────────────────────────────────────────────────────────────
def cmd_extract(a) -> None:
    import timm
    import torch
    import torch.nn.functional as F

    work = Path(a.work)
    (work / "feats").mkdir(exist_ok=True)
    torch.set_num_threads(a.threads)
    torch.manual_seed(0)
    mm = np.load(work / "images.npy", mmap_mode="r")
    is_vit = a.model.startswith("vit_") or "eva" in a.model
    kw = {"img_size": a.img} if is_vit else {}
    try:
        model = timm.create_model(a.model, pretrained=True, num_classes=0, **kw)
    except TypeError:
        model = timm.create_model(a.model, pretrained=True, num_classes=0)
    model.eval()
    cfg = model.pretrained_cfg
    mean = torch.tensor(cfg["mean"]).view(1, 3, 1, 1)
    std = torch.tensor(cfg["std"]).view(1, 3, 1, 1)
    prefix = getattr(model, "num_prefix_tokens", 0)
    resized = int(a.img * EVAL_RESIZE_RATIO)
    off = (resized - a.img) // 2
    batch = 32 if a.img <= 256 else 8
    out: dict[str, list] = {"cls": [], "mean": [], "pooled": []}
    t0 = time.time()
    with torch.inference_mode():
        for i in range(0, mm.shape[0], batch):
            x = torch.from_numpy(np.ascontiguousarray(mm[i:i + batch])).permute(0, 3, 1, 2).float() / 255.0
            x = F.interpolate(x, size=(resized, resized), mode="bicubic", antialias=True,
                              align_corners=False).clamp_(0, 1)
            x = (x[:, :, off:off + a.img, off:off + a.img] - mean) / std
            if is_vit:
                tok = model.forward_features(x)               # [B, prefix + patches, D]
                out["cls"].append(tok[:, 0].numpy())
                out["mean"].append(tok[:, prefix:].mean(1).numpy())
                out["pooled"].append(model.forward_head(tok, pre_logits=True).numpy())
            else:
                out["cls"].append(model(x).numpy())           # pooled pre-classifier features
            if (i // batch) % 20 == 0:
                el = time.time() - t0
                print(f"{a.name} {i}/{mm.shape[0]} {el:.0f}s {(i + batch) / max(el, 1e-6):.1f} img/s",
                      flush=True)
    el = time.time() - t0
    arrays = {k: np.concatenate(v).astype(np.float32) for k, v in out.items() if v}
    np.savez(work / "feats" / f"{a.name}.npz", **arrays)
    info = {"name": a.name, "model_id": a.model, "img": a.img,
            "params_m": sum(p.numel() for p in model.parameters()) / 1e6,
            "dim": int(arrays["cls"].shape[1]), "img_per_s": mm.shape[0] / el,
            "threads": a.threads, "license": cfg.get("license")}
    (work / "feats" / f"{a.name}.json").write_text(json.dumps(info, indent=1))
    print(f"done {a.name}: {arrays['cls'].shape}, {info['img_per_s']:.1f} img/s, licence {info['license']}")


# ── probe ───────────────────────────────────────────────────────────────────
def _fit_predict(Xtr, ytr, gtr, Xte, seed, disease):
    from sklearn.linear_model import LogisticRegression
    from sklearn.metrics import f1_score
    from sklearn.model_selection import StratifiedGroupKFold
    from sklearn.pipeline import make_pipeline
    from sklearn.preprocessing import StandardScaler

    # C is chosen on one inner grouped split of the training folds only.
    a, b = next(StratifiedGroupKFold(n_splits=4, shuffle=True, random_state=seed).split(Xtr, ytr, gtr))
    sc = StandardScaler().fit(Xtr[a])
    Xa, Xb = sc.transform(Xtr[a]), sc.transform(Xtr[b])
    scored = []
    for c in C_GRID:
        clf = LogisticRegression(C=c, max_iter=200, tol=1e-3).fit(Xa, ytr[a])
        scored.append((f1_score(ytr[b], clf.predict(Xb), labels=disease, average="macro",
                                zero_division=0), -c))
    best_c = -max(scored)[1]
    clf = make_pipeline(StandardScaler(), LogisticRegression(C=best_c, max_iter=300, tol=1e-3))
    return clf.fit(Xtr, ytr).predict(Xte)


def _out_of_fold(X, y, fam, ok, seed, disease):
    from sklearn.model_selection import StratifiedGroupKFold

    idx = np.where(ok)[0]
    pred = np.full(len(y), -1)
    for tr, te in StratifiedGroupKFold(n_splits=5, shuffle=True, random_state=seed).split(
            X[idx], y[idx], fam[idx]):
        pred[idx[te]] = _fit_predict(X[idx][tr], y[idx][tr], fam[idx][tr], X[idx][te], seed, disease)
    return pred


def _metrics(y, p, classes, min_support):
    from sklearn.metrics import f1_score, recall_score

    disease = [i for i, c in enumerate(classes) if c not in NON_DISEASE]
    present = [i for i in disease if (y == i).any()]
    supported = [i for i in disease if (y == i).sum() >= min_support]
    rec = recall_score(y, p, labels=range(len(classes)), average=None, zero_division=0)
    out = {
        "accuracy": float((y == p).mean()),
        "disease_macro_f1": float(f1_score(y, p, labels=present, average="macro", zero_division=0)),
        "supported_macro_f1": float(f1_score(y, p, labels=supported, average="macro", zero_division=0)),
    }
    if "healthy" in classes:
        h = y == classes.index("healthy")
        out["healthy_false_fire"] = float(np.isin(p[h], disease).mean()) if h.any() else float("nan")
    out["recall"] = {classes[i]: round(float(rec[i]), 3) for i in range(len(classes)) if (y == i).any()}
    return out, [classes[i] for i in supported]


def cmd_probe(a) -> None:
    import warnings

    warnings.filterwarnings("ignore")
    work = Path(a.work)
    (work / "probes").mkdir(exist_ok=True)
    classes, y, fam, ok, ev = _load_rows(work)
    disease = [i for i, c in enumerate(classes) if c not in NON_DISEASE]
    for arm in a.arms:
        name, _, pool = arm.partition(":")
        pool = pool or "cls"
        X = np.load(work / "feats" / f"{name}.npz")[pool].astype(np.float32)
        runs, preds = [], {}
        for seed in SEEDS:
            pred = _out_of_fold(X, y, fam, ok, seed, disease)
            m, supported = _metrics(y[ev], pred[ev], classes, a.min_support)
            runs.append(m)
            preds[f"pred_seed{seed}"] = pred
        scalars = [k for k, v in runs[0].items() if isinstance(v, float)]
        mean = {k: float(np.mean([r[k] for r in runs])) for k in scalars}
        tag = f"{name}__{pool}"
        np.savez(work / "probes" / f"{tag}.npz", **preds)
        (work / "probes" / f"{tag}.json").write_text(json.dumps(
            {"arm": tag, "dim": int(X.shape[1]), "n_scored": int(ev.sum()), "classes": classes,
             "supported_classes": supported, "mean": mean,
             "split_sd": {k: float(np.std([r[k] for r in runs])) for k in scalars},
             "recall_seed0": runs[0]["recall"]}, indent=1))
        print(tag, f"dim={X.shape[1]}", " ".join(f"{k}={v:.3f}" for k, v in mean.items()), flush=True)


# ── compare ─────────────────────────────────────────────────────────────────
def _family_bootstrap(yt, pa, pb, groups, stat, n_boot, seed=0):
    """Paired difference of `stat`, resampling whole capture families."""
    rng = np.random.default_rng(seed)
    members = {}
    for i, g in enumerate(groups):
        members.setdefault(g, []).append(i)
    fams = [np.array(v) for v in members.values()]
    d = np.empty(n_boot)
    for b in range(n_boot):
        idx = np.concatenate([fams[j] for j in rng.integers(0, len(fams), len(fams))])
        d[b] = stat(yt[idx], pa[idx]) - stat(yt[idx], pb[idx])
    return float(stat(yt, pa) - stat(yt, pb)), float(np.percentile(d, 2.5)), float(np.percentile(d, 97.5))


def cmd_compare(a) -> None:
    from sklearn.metrics import f1_score

    sys.path.insert(0, str(REPO / "server" / "tools"))
    import eval_bootstrap as eb  # the project's own instrument

    work = Path(a.work)
    classes, y, fam, _ok, ev = _load_rows(work)
    yt, g = y[ev], fam[ev]
    disease = [i for i, c in enumerate(classes) if c not in NON_DISEASE]
    supported = [i for i in disease if (yt == i).sum() >= a.min_support]
    counts = {classes[i]: int((yt == i).sum()) for i in range(len(classes))}
    print(f"scored rows {len(yt)}, families {len(set(g))}, per class {counts}")
    print(f"supported classes (>= {a.min_support} rows): {[classes[i] for i in supported]}\n")

    def sup_f1(t, p):
        return f1_score(t, p, labels=supported, average="macro", zero_division=0)

    def acc(t, p):
        return float((t == p).mean())

    name, _, pool = a.baseline.partition(":")
    base = f"{name}__{pool or 'cls'}"
    bp = np.load(work / "probes" / f"{base}.npz")["pred_seed0"][ev]
    fmt = "{:<28}{:>8}{:>7}{:>9}{:>9}  {:<26}{:<26}{}"
    print(fmt.format("arm", "params", "img/s", "sup-F1", "acc", "d sup-F1 [95% CI]", "d acc [95% CI]", "licence"))
    for f in sorted((work / "probes").glob("*.json")):
        j = json.loads(f.read_text())
        info = json.loads((work / "feats" / f"{j['arm'].split('__')[0]}.json").read_text())
        d1 = d2 = "baseline" if j["arm"] == base else ""
        if j["arm"] != base:
            p = np.load(work / "probes" / f"{j['arm']}.npz")["pred_seed0"][ev]
            d1 = "{:+.3f} [{:+.3f}, {:+.3f}]".format(*_family_bootstrap(yt, p, bp, g, sup_f1, a.n_boot))
            d2 = "{:+.3f} [{:+.3f}, {:+.3f}]".format(*_family_bootstrap(yt, p, bp, g, acc, a.n_boot))
        print(fmt.format(j["arm"], f"{info['params_m']:.1f}M", f"{info['img_per_s']:.1f}",
                         f"{j['mean']['supported_macro_f1']:.3f}", f"{j['mean']['accuracy']:.3f}",
                         d1, d2, info.get("license")))
    one = eb.bootstrap_macro_f1_ci(yt, bp, classes, n_boot=a.n_boot, group_ids=list(g))
    print(f"\nbaseline all-class disease macro-F1 {one['point']:.3f}, 95% half-width "
          f"{one['ci_half_width']:.3f}: this is why the table reads the supported classes.")
    print("Means are over 3 CV seeds; intervals are a paired family bootstrap on seed 0.")
    print("img/s is only comparable between arms extracted alone with the same --threads.")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("cache")
    c.add_argument("root")
    c.add_argument("work")
    c.add_argument("--workers", type=int, default=4)
    c.set_defaults(fn=cmd_cache)
    e = sub.add_parser("extract")
    e.add_argument("work")
    e.add_argument("name")
    e.add_argument("model")
    e.add_argument("--img", type=int, default=224)
    e.add_argument("--threads", type=int, default=3)
    e.set_defaults(fn=cmd_extract)
    p = sub.add_parser("probe")
    p.add_argument("work")
    p.add_argument("arms", nargs="+")
    p.add_argument("--min-support", type=int, default=30)
    p.set_defaults(fn=cmd_probe)
    m = sub.add_parser("compare")
    m.add_argument("work")
    m.add_argument("baseline")
    m.add_argument("--n-boot", type=int, default=2000)
    m.add_argument("--min-support", type=int, default=30)
    m.set_defaults(fn=cmd_compare)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
