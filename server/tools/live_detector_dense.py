"""Private §3 live data and evaluation helpers. Training stays in the notebook."""

from __future__ import annotations

import json
import random
import re
import shutil
from collections import Counter
from pathlib import Path

import numpy as np
import yaml
from PIL import Image

BUCKETS = ("<16", "16-32", "32-64", ">64")
SCORE, NMS, MAX_DET = 0.35, 0.50, 32
TOLERANCE = 0.01


def plantdoc_license(revision):
    """Verify the mirror card for this run, or explicit terms from the original detection repo."""
    import requests
    from huggingface_hub import HfApi

    repo = "agyaatcoder/PlantDoc"
    info = HfApi().dataset_info(repo, revision=revision, timeout=20)
    declared = getattr(info.card_data, "license", None)
    if isinstance(declared, list) and len(declared) == 1:
        declared = declared[0]
    if declared in ("cc-by-4.0", "cc0-1.0", "mit", "apache-2.0"):
        return dict(source=repo, revision=revision, license=declared)
    if declared not in (None, "", "unknown", "other"):
        raise ValueError(f"unapproved PlantDoc licence: {declared}")
    url = "https://raw.githubusercontent.com/pratikkayal/PlantDoc-Object-Detection-Dataset/master/"
    for file in ("README.md", "LICENSE"):
        response = requests.get(url + file, timeout=10)
        if response.ok and re.search(
            r"creativecommons\.org/licenses/by/4\.0/|\bCC BY 4\.0\b|Creative Commons Attribution 4\.0",
            response.text, re.I,
        ):
            return dict(source=url + file, revision=revision, license="cc-by-4.0")
    raise ValueError("unverified PlantDoc detection licence")


def _indoor_archive(revisions):
    """§2 lacks per-photo rights for this archive. Only admit an exact public CC0 release."""
    import requests

    slug = "abdulahad0296/indoor-plant-disease-detection-dataset"
    version = revisions.get(slug, {}).get("kaggle_version")
    if not version:
        return None
    try:
        response = requests.get("https://www.kaggle.com/api/v1/datasets/view/" + slug, timeout=10)
        response.raise_for_status()
        meta = response.json()
    except (requests.RequestException, ValueError):
        return None
    if (meta.get("ref") == slug and str(meta.get("currentVersionNumber")) == str(version)
            and meta.get("isPrivate") is False and meta.get("licenseName") in ("CC0-1.0", "CC0: Public Domain")):
        return dict(license_id="cc0", creator=slug.split("/")[0],
                    source_url="https://www.kaggle.com/datasets/" + slug + "/versions/" + str(version),
                    license_url="https://creativecommons.org/publicdomain/zero/1.0/")
    return None


def _group(sc):
    source = sc.get("source", "")
    if source in {"supplement", "supplement_train_only", "supplement_boundary"}:
        source = "supplement"
    return source, sc.get("capture_family_id") or sc.get("plant_id")


def _eligible(sc):
    """§2 records even unknown rights. Only use attributable, permissive rows here."""
    source, group = _group(sc)
    if not group or sc.get("diagnosis") == "not_a_plant":
        return False
    if source == "supplement":
        if sc.get("subject_domain") != "houseplant" or not sc.get("capture_family_id"):
            return False
    elif source != "inat" or sc.get("diagnosis") != "healthy":
        return False
    return (sc.get("license_id") in {"cc0", "cc-by", "cc-by-2.0", "cc-by-4.0"}
            and bool(sc.get("creator") and sc.get("license_url") and sc.get("source_url")))


def _archive_rights(path, sc, indoor):
    if not sc.get("plant_id") or re.search(r"aug|rotated|flipped", path.stem, re.I):
        return None
    if sc.get("source") == "kaggle_houseplant":
        return indoor
    # §2 pools two archives. Require the exact 24-character slug tag AND an
    # Aloe folder. The itselif CC0 inventory is in DATASET_LABELING_PLAN.md.
    slug = "ornamental-plant-diseases-master-dataset"
    if (sc.get("source") == "kaggle_ornamental" and path.stem.startswith(f"orn_{slug[:24]}_")
            and "aloe" in path.stem.lower()):
        return dict(license_id="cc0", creator="itselif",
                    source_url="https://www.kaggle.com/datasets/itselif/" + slug,
                    license_url="https://creativecommons.org/publicdomain/zero/1.0/")
    return None


def _phash_bits(p, phash):
    value = phash(p)
    if value is None:
        raise ValueError("unreadable image in live split audit")
    return int(str(value), 16)


def sources(det, train, splits, box_index, images, read, phash, seed, indoor=None):
    """Use only the post-pruning tree. Keep boxed supplement families out of BOTH pseudo sets."""
    blocked = {("supplement", entry["group"]) for entry in box_index.values()}
    held = set()
    for root in splits:
        for path in images(root):
            blocked.add(_group(read(path) or {}))
            held.add(_phash_bits(path, phash))
    validation = sorted((det / "images/val").glob("plantdoc_*.jpg"))
    val_bits = {_phash_bits(p, phash) for p in (det / "images/val").glob("*.jpg")}
    held.update(val_bits)

    def near(bits, others):
        return any((bits ^ other).bit_count() <= 6 for other in others)

    parents = []
    # Detector train can include parents of classifier indomain/conformal rows.
    # Check every held split, including parents whose crops would evade a pHash.
    train_bits = set()
    for p in sorted((det / "images/train").glob("plantdoc_train_*.jpg")):
        bits = _phash_bits(p, phash)
        train_bits.add(bits)
        if ("plantdoc", p.stem) not in blocked and not near(bits, held):
            parents.append(p)
    # Don't count near-copies already seen by the base detector in the zoom diagnostic.
    validation = [p for p in validation if not near(_phash_bits(p, phash), train_bits)]
    if not parents or not validation:
        raise ValueError("empty live PlantDoc split")

    eligible = []
    for path in sorted(images(train)):
        sc = read(path) or {}
        if _group(sc) in blocked:
            continue
        rights = _archive_rights(path, sc, indoor)
        if rights:
            eligible.append((path, {**sc, **rights}))
        elif _eligible(sc):
            eligible.append((path, sc))
    random.Random(seed).shuffle(eligible)
    # One per family, also suppress cross-source near duplicates. All classifier
    # splits were already SHA/pHash audited against train, including holdout.
    seen = held | train_bits
    pool = []
    for path, sc in eligible:
        if _group(sc) in blocked:
            continue
        bits = _phash_bits(path, phash)
        if near(bits, seen):
            continue
        blocked.add(_group(sc))
        seen.add(bits)
        pool.append((path, sc))
        if len(pool) == 640:
            break
    return parents, validation, pool


def _read_boxes(path):
    """An empty or missing label is a background photo, as Ultralytics reads it."""
    label = path.parents[2] / "labels" / path.parent.name / (path.stem + ".txt")
    if not label.is_file() or not label.read_text().strip():
        return np.zeros((0, 4))
    return np.loadtxt(label, ndmin=2)[:, 1:]


def _write_boxes(root, split, stem, boxes):
    label = root / "labels" / split / (stem + ".txt")
    label.write_text("".join("0 " + " ".join(f"{v:.9f}" for v in row) + "\n" for row in boxes))


def _zoom(paths, rng):
    """Tile full photos with a gutter. Use integer raster dimensions for BOTH axes."""
    canvas = Image.new("RGB", (640, 640), (114, 114, 114))
    labels = []
    cell = 320 if len(paths) > 1 else 640
    for i, path in enumerate(paths):
        boxes = _read_boxes(path)
        with Image.open(path) as image:
            # Bias toward useful sizes without deleting out-of-band annotations.
            edges = np.sqrt(np.prod(boxes[:, 2:] * image.size, axis=1)) / max(image.size)

            def useful(side, edges=edges):
                pixels = edges * side
                return int(((pixels >= 10) & (pixels <= 60)).sum()) + int(((pixels >= 10) & (pixels < 32)).sum())

            side = max((rng.randint(160, 304 if cell == 320 else 384) for _ in range(4)), key=useful)
            w, h = (max(1, round(d * side / max(image.size))) for d in image.size)
            x = i % 2 * cell + rng.randint(4, cell - w - 4)
            y = i // 2 * cell + rng.randint(4, cell - h - 4)
            canvas.paste(image.resize((w, h), Image.Resampling.LANCZOS), (x, y))
        # Intersect pre-existing edge overhangs with the source, never the neighbour.
        lo = np.maximum(0, boxes[:, :2] - boxes[:, 2:] / 2)
        hi = np.minimum(1, boxes[:, :2] + boxes[:, 2:] / 2)
        centers = (lo + hi) / 2 * [w, h] + [x, y]
        labels.extend(np.column_stack((centers, (hi - lo) * [w, h])) / 640)
    return canvas, np.asarray(labels)


def synthesize(root, split, paths, seed):
    """Use each parent once per split. No shared parents across bootstrap units."""
    rng = random.Random(seed)
    paths = list(paths)
    rng.shuffle(paths)
    count = 0
    while paths:
        n = 4 if len(paths) >= 4 and rng.random() < 0.5 else 1
        canvas, boxes = _zoom([paths.pop() for _ in range(n)], rng)
        stem = f"zoom_{count:05}"
        canvas.save(root / "images" / split / (stem + ".jpg"), quality=95)
        _write_boxes(root, split, stem, boxes)
        count += 1
    return count


def _iou(box, others):
    overlap = np.maximum(0, np.minimum(box[2:], others[:, 2:]) - np.maximum(box[:2], others[:, :2]))
    area = np.prod(overlap, axis=1)
    union = np.prod(box[2:] - box[:2]) + np.prod(others[:, 2:] - others[:, :2], axis=1) - area
    return area / np.maximum(union, 1e-12)


def filter_pseudo(cxwh, leaf_scores, plant_scores, base_xyxy, size):
    """Teacher boxes are normalized to the original unpadded frame. Base is in pixels."""
    if not all(np.isfinite(a).all() for a in (cxwh, leaf_scores, plant_scores, base_xyxy)):
        return None
    scale = np.array(size) * (640 / max(size))
    corners = np.column_stack((cxwh[:, :2] - cxwh[:, 2:] / 2, cxwh[:, :2] + cxwh[:, 2:] / 2))
    corners = np.clip(corners, 0, 1)
    sides = (corners[:, 2:] - corners[:, :2]) * scale
    # Require a broader plant localization as well as distinct leaf detections.
    plants = corners[(plant_scores >= 0.25) & (sides.min(axis=1) >= 120)]
    if not len(plants):
        return None
    valid = ((leaf_scores >= 0.30) & (leaf_scores > plant_scores)
             & (sides.min(axis=1) >= 10) & (sides.max(axis=1) <= 240)
             & (sides.max(axis=1) <= 5 * sides.min(axis=1)))
    keep = []
    for idx in np.argsort(-leaf_scores):
        if valid[idx] and (not keep or _iou(corners[idx], corners[keep]).max() <= 0.45):
            keep.append(idx)
    if not 4 <= len(keep) <= 24:
        return None
    boxes = corners[keep]
    centers = (boxes[:, :2] + boxes[:, 2:]) / 2
    if not any(((centers >= p[:2]) & (centers <= p[2:])).all(axis=1).mean() >= 0.75 for p in plants):
        return None
    # A silent Stage 1 must not veto the very frames we need to recover.
    # When it fires, demand agreement on at least half its confident predictions.
    if len(base_xyxy):
        agree = sum(_iou(b / np.tile(size, 2), boxes).max() >= 0.40 for b in base_xyxy)
        if 2 * agree < len(base_xyxy):
            return None
    return np.column_stack((centers, boxes[:, 2:] - boxes[:, :2]))


def _predict(model, paths, size):
    results = model.predict([str(p) for p in paths], imgsz=size, rect=False, device=0,
                            conf=SCORE, iou=NMS, max_det=MAX_DET, verbose=False, save=False)
    for path, pred in zip(paths, results, strict=True):
        if Path(pred.path).resolve() != path.resolve():
            raise ValueError("unpaired live predictions")
    return results


def pseudo_label(root, pool, base, infer, report):
    counts = Counter()
    credits = []
    silent = 0
    for start in range(0, len(pool), 4):
        chunk = pool[start:start + 4]
        paths = [p for p, _ in chunk]
        photos = []
        for p in paths:
            with Image.open(p) as im:
                photos.append(im.convert("RGB"))
        boxes, scores = infer(photos)
        predictions = _predict(base, paths, 640)
        for i, ((path, sc), pred) in enumerate(zip(chunk, predictions, strict=True)):
            labels = filter_pseudo(boxes[i], scores[i, :, 0], scores[i, :, 1],
                                   pred.boxes.xyxy.cpu().numpy(), photos[i].size)
            if labels is None:
                continue
            # Randomized family order fixed before inference. Reserve every fifth
            # accepted family, including the first. Never validate on a fitted row.
            split = "pseudo_val" if len(credits) % 5 == 0 else "train"
            stem = f"pseudo_{start + i:04}"
            shutil.copyfile(path, root / "images" / split / (stem + ".jpg"))
            _write_boxes(root, split, stem, labels)
            counts[split] += 1
            silent += int(len(pred.boxes) == 0)
            credits.append(dict(stem=stem, split=split, **{k: sc.get(k) for k in (
                "source", "source_item_id", "creator", "attribution", "source_url", "license_id", "license_url")}))
    (root / "credits.json").write_text(json.dumps(credits, indent=2))
    report.update(pseudo_train=counts["train"], pseudo_val=counts["pseudo_val"], accepted_on_silent_base=silent,
                  by_source=dict(Counter(c["source"] for c in credits)),
                  by_license=dict(Counter(c["license_id"] for c in credits)))


def prepare(root, cache, det, train, splits, box_index, images, read, phash, seed, base, report, revisions, teacher):
    root.mkdir(parents=True, exist_ok=False)
    for split in ("train", "zoom_val", "pseudo_val"):
        for kind in ("images", "labels"):
            (root / kind / split).mkdir(parents=True)
    indoor = _indoor_archive(revisions)
    report["indoor_archive"] = indoor or "excluded (no verified CC0 version)"
    parents, validation, pool = sources(det, train, splits, box_index, images, read, phash, seed, indoor)
    report.update(plantdoc_train=len(parents), plantdoc_val=len(validation), pseudo_candidates=len(pool),
                  original_val_images=len(list(images(det / "images/val"))))
    for p in parents:
        shutil.copyfile(p, root / "images/train" / p.name)
        shutil.copyfile(det / "labels/train" / (p.stem + ".txt"), root / "labels/train" / (p.stem + ".txt"))
    report["zoom_train"] = synthesize(root, "train", parents, seed)
    report["zoom_val"] = synthesize(root, "zoom_val", validation, seed + 1)
    boxes = np.concatenate([_read_boxes(p) for p in (root / "images/train").glob("zoom_*.jpg")])
    edges = np.sqrt(np.prod(boxes[:, 2:], axis=1)) * 640
    report.update(zoom_train_boxes=len(edges), zoom_train_10_to_60=int(((10 <= edges) & (edges <= 60)).sum()))
    if not pool:
        raise ValueError("no licensed whole-plant candidates")
    pseudo_label(root, pool, base, teacher(cache, report), report)
    if not report["pseudo_train"]:
        raise ValueError("insufficient pseudo families after filtering")
    # Never call this data.yaml. §3 searches the entire data tree for user datasets.
    spec = root / "dense.yaml"
    spec.write_text(yaml.safe_dump(dict(path=str(root.resolve()), train="images/train",
                                        val="images/zoom_val", names=["plant_leaf"], nc=1)))
    return spec


def match(boxes, predictions, shape, size):
    """Match confidence-ordered predictions once at IoU .50, then bin by GT sqrt(area)."""
    h, w = shape
    xy = boxes[:, :2] * [w, h]
    wh = boxes[:, 2:] * [w, h]
    truth = np.column_stack((xy - wh / 2, xy + wh / 2))
    edge = np.sqrt(np.prod(wh, axis=1)) * size / max(w, h)
    bins = (edge >= 16).astype(int) + (edge >= 32) + (edge > 64)
    hits = np.zeros(len(truth), dtype=bool)
    for pred in predictions if len(truth) else ():
        ious = _iou(pred, truth)
        ious[hits] = -1
        best = ious.argmax()
        if ious[best] >= 0.5:
            hits[best] = True
    return np.stack((np.bincount(bins[hits], minlength=4), np.bincount(bins, minlength=4)))


def _ratio(num, den):
    return float(num / den) if den else None


def _recall(tp, total):
    return {"tp": int(tp), "boxes": int(total), "recall": _ratio(tp, total)}


def evaluate(model, root, split, size):
    paths = sorted((root / "images" / split).glob("*.jpg"))
    if not paths:
        return {"skipped": True, "images": 0}, None
    rows = []
    detected = 0
    for start in range(0, len(paths), 32):
        chunk = paths[start:start + 32]
        for path, pred in zip(chunk, _predict(model, chunk, size), strict=True):
            predictions = pred.boxes.xyxy.cpu().numpy()
            detected += len(predictions)
            rows.append(match(_read_boxes(path), predictions, pred.orig_shape, size))
    rows = np.stack(rows)
    tp, total = rows.sum(axis=0)
    metrics = dict(images=len(rows), **_recall(tp.sum(), total.sum()),
                   precision=_ratio(tp.sum(), detected), predictions=detected,
                   zero_match_frames=int((rows[:, 0].sum(axis=1) == 0).sum()),
                   under32=_recall(tp[:2].sum(), total[:2].sum()),
                   buckets={key: _recall(tp[i], total[i]) for i, key in enumerate(BUCKETS)})
    return metrics, rows


def paired_interval(old, new, seed):
    """Resample disjoint canvases or one-photo families. Never bootstrap boxes."""
    if old is None or new is None:
        return None
    if not np.array_equal(old[:, 1], new[:, 1]):
        raise ValueError("different validation denominators")
    rng = np.random.default_rng(seed)
    sample = rng.integers(len(old), size=(1000, len(old)))
    result = {}
    for key, end in (("all", 4), ("under32", 2)):
        den = old[:, 1, :end].sum(axis=1)[sample].sum(axis=1)
        diff = (new[:, 0, :end] - old[:, 0, :end]).sum(axis=1)[sample].sum(axis=1)
        result[key] = (np.quantile(diff[den > 0] / den[den > 0], [0.025, 0.975]).tolist()
                       if den.any() else None)
    return result


def compare(root, models, seed, report, log):
    report["instrument"] = dict(runtime="ultralytics_pt", score=SCORE, nms=NMS, max_det=MAX_DET,
                                iou=0.5, size="sqrt(area) after letterbox", pseudo_val="pseudo-labels only")
    for split in ("zoom_val", "pseudo_val"):
        report[split] = {}
        for size in (320, 640):
            row = report[split][str(size)] = {}
            rows = []
            for name in ("stage1", "dense"):
                row[name], counts = evaluate(models[name], root, split, size)
                rows.append(counts)
            row["paired_delta_95"] = paired_interval(*rows, seed)
            log(dict(phase="live_dense_eval", split=split, imgsz=size, **row))
            print(f"Live {split} {size}px (pseudo-labels)" if split == "pseudo_val"
                  else f"Live {split} {size}px (PlantDoc boxes)", row)


def compare_original(det, models, seed, report, log):
    """Score the original detector val at the phone's settings, the same instrument as zoom.

    Ultralytics' .val() reports recall at each model's own best-F1 confidence,
    so two checkpoints would be compared at different thresholds. The phone
    keeps boxes at SCORE, so the recall tolerance is judged here instead.
    Background photos (empty labels) add predictions but no boxes.
    """
    report["original_val_phone"] = {}
    for size in (320, 640):
        row = report["original_val_phone"][str(size)] = {}
        rows = []
        for name in ("stage1", "dense"):
            row[name], counts = evaluate(models[name], det, "val", size)
            rows.append(counts)
        row["paired_delta_95"] = paired_interval(*rows, seed)
        log(dict(phase="live_dense_eval", split="original_val_phone", imgsz=size, **row))
        print(f"Live original val {size}px (phone settings)", row)


def gate(report):
    """Both recall checks use the phone's settings (SCORE, NMS, MAX_DET), matched at IoU .50.

    report["original_val"] (Ultralytics' operating point) stays for the model card only.
    """
    original = report["original_val"]
    val = report.get("original_val_phone") or {}
    zoom = report["zoom_val"]["640"]
    for name in ("stage1", "dense"):
        for size in ("320", "640"):
            recall = original[name][size].get("recall")
            if recall is None or not 0 <= recall <= 1:
                return "missing original validation"
            recall = (val.get(size, {}).get(name) or {}).get("recall")
            if recall is None or not 0 <= recall <= 1:
                return "missing original validation at phone settings"
        small = zoom[name]["under32"]
        if not small["boxes"] or not 0 <= small["recall"] <= 1:
            return "missing small-box validation"
    if val["640"]["dense"]["boxes"] != val["640"]["stage1"]["boxes"]:
        return "different original denominators"
    if val["640"]["dense"]["recall"] < val["640"]["stage1"]["recall"] - TOLERANCE:
        return "original 640 recall loss at phone settings exceeds 0.01"
    if zoom["dense"]["under32"]["boxes"] != zoom["stage1"]["under32"]["boxes"]:
        return "different zoom denominators"
    if zoom["dense"]["under32"]["tp"] <= zoom["stage1"]["under32"]["tp"]:
        return "no gain on zoom <32px at 640"
    # A gain of a few boxes can be noise: the paired 95% interval must clear zero.
    interval = (zoom.get("paired_delta_95") or {}).get("under32")
    if not interval or not interval[0] > 0:
        return "zoom <32px gain at 640 not significant (paired 95% interval reaches 0)"
    return None
