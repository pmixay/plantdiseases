"""Scratch D-FINE-N driver for use from notebook §3 on the box only.

The notebook owns the training/export callback. Nothing here writes a bundle.
Run from server/ as described in README.md.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
from pathlib import Path

import numpy as np
import onnx
import yaml
from PIL import Image

from bundle import DETR_LAYOUT
from detector import DETECTOR_IMG_SIZE, LeafDetector, letterbox


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def convert(root: Path, split: str, work: Path) -> dict:
    """Preserve §3 membership and render the serving letterbox before upstream resize."""
    images = root / "images" / split
    labels = root / "labels" / split
    paths = sorted(p for p in images.iterdir() if p.is_file())
    if not paths or {p.stem for p in paths} != {p.stem for p in labels.glob("*.txt")}:
        raise ValueError(f"{split}: need a label file for each image, including backgrounds")
    if len(paths) != len({p.stem for p in paths}):
        raise ValueError(f"{split}: duplicate stems")
    dest = work / split
    dest.mkdir()
    size = DETECTOR_IMG_SIZE
    rows, annotations = [], []
    identity = hashlib.sha256()
    for i, path in enumerate(paths, 1):
        label = labels / f"{path.stem}.txt"
        identity.update(f"{path.name}\0{digest(path)}\0{digest(label)}\n".encode())
        with Image.open(path) as original:
            width, height = original.size
            data, scale, (px, py) = letterbox(original.convert("RGB"), size)
        pixels = np.rint(data[0].transpose(1, 2, 0) * 255).astype(np.uint8)
        name = f"{i}.png"
        Image.fromarray(pixels).save(dest / name)
        rows.append(dict(id=i, file_name=name, width=size, height=size))
        for line in label.read_text().splitlines():
            if not line.strip():
                continue
            cls, cx, cy, w, h = map(float, line.split())
            if cls != 0 or not all(0 < v <= 1 for v in (cx, cy, w, h)):
                raise ValueError(f"Bad single-class box in {label}")
            # Clip overshooting edges to the photo before adding the pad.
            left, right = max(0, cx - w / 2), min(1, cx + w / 2)
            top, bottom = max(0, cy - h / 2), min(1, cy + h / 2)
            x, y = px + left * width * scale, py + top * height * scale
            bw, bh = (right - left) * width * scale, (bottom - top) * height * scale
            annotations.append(dict(id=len(annotations) + 1, image_id=i, category_id=0,
                                    bbox=[x, y, bw, bh], area=bw * bh, iscrowd=0))
    if not annotations:
        raise ValueError(f"{split} has no positive boxes")
    coco = dict(info={}, images=rows, annotations=annotations,
                categories=[dict(id=0, name="plant_leaf", supercategory="plant")])
    (work / f"{split}.json").write_text(json.dumps(coco))
    return dict(images=len(rows), boxes=len(annotations), sha256=identity.hexdigest())


def prepare(dataset: Path, work: Path, base_config: Path, smoke: bool) -> Path:
    """Only accept the generated §3 tree. No resplit or implicit COCO remapping."""
    spec = yaml.safe_load(dataset.read_text())
    root = dataset.parent.resolve()
    if (spec.get("names") != ["plant_leaf"] or spec.get("nc") != 1
            or Path(spec["path"]).resolve() != root
            or any(spec.get(s) != f"images/{s}" for s in ("train", "val"))):
        raise ValueError("Expected the generated §3 plant_leaf.yaml")
    work.mkdir(parents=True, exist_ok=False)
    cfg = {"__include__": [str(base_config.resolve(strict=True))],
           "output_dir": str(work / "fit"), "num_classes": 1,
           "remap_mscoco_category": False, "HGNetv2": {"pretrained": False},
           "epoches": 1 if smoke else 60, "checkpoint_freq": 1,
           "eval_spatial_size": [DETECTOR_IMG_SIZE] * 2}
    counts = {}
    for split in ("train", "val"):
        counts[split] = convert(root, split, work)
        cfg[f"{split}_dataloader"] = {
            "total_batch_size": 16,
            "dataset": {"img_folder": str(work / split), "ann_file": str(work / f"{split}.json")},
        }
    # Keep the second (no heavy augmentation) stage inside the shortened run.
    cfg["train_dataloader"]["collate_fn"] = {"stop_epoch": 50}
    (work / "splits.json").write_text(json.dumps(counts, indent=2))
    config = work / "leaf.yml"
    config.write_text(yaml.safe_dump(cfg, sort_keys=False))
    return config


def parity(work: Path, reference) -> None:
    """Compare every query against CPU eager on a fixed sample before timing."""
    graph = onnx.load(work / "detector.onnx", load_external_data=False)
    onnx.checker.check_model(graph)
    if (graph.functions or any(op.domain not in ("", "ai.onnx") for op in graph.opset_import)
            or any(t.external_data for t in graph.graph.initializer)
            or any(node.op_type == "NonMaxSuppression" for node in graph.graph.node)):
        raise ValueError("Require standard ONNX, inline weights and external NMS")
    det = LeafDetector(work / "detector.onnx")
    paths = sorted((work / "val").glob("*.png"))
    if not paths:
        raise ValueError("No validation images")
    rng = np.random.default_rng(0)
    worst = {"boxes": 0.0, "scores": 0.0}
    for i in rng.permutation(len(paths))[:32]:
        with Image.open(paths[i]) as image:
            x, _, _ = letterbox(image)
        tensors = det.model.run(["boxes", "scores"], {det.input_name: x})
        for name, actual, expected in zip(worst, tensors, reference(x), strict=True):
            np.testing.assert_allclose(actual, expected, rtol=1e-4, atol=1e-4, equal_nan=False)
            worst[name] = max(worst[name], float(np.max(np.abs(actual - expected))))
            if name == "scores":
                for floor in (det.min_confidence, 0.40):
                    np.testing.assert_array_equal(actual >= floor, expected >= floor)
    print("Parity OK, worst absolute errors", worst)


def run(*, dataset, work, repo, base_config, weights, weights_sha256, revision,
        fit_export, smoke=True, seed=0):
    """Call §3's isolated GPU experiment with a pinned checkout and local base weights."""
    work, repo, weights = (Path(p).resolve() for p in (work, repo, weights))
    if not (repo / "train.py").is_file() or digest(weights) != weights_sha256:
        raise ValueError("Check upstream train.py and approved base checkpoint SHA-256")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()
    if head != revision or subprocess.check_output(["git", "status", "--porcelain"], cwd=repo):
        raise ValueError("Require a clean checkout at the reviewed commit")
    config = prepare(Path(dataset), work, repo / base_config, smoke)
    (work / "trial.json").write_text(json.dumps(dict(
        revision=head, weights_sha256=weights_sha256, seed=seed, smoke=smoke,
        config_sha256=digest(config)), indent=2))
    checkpoint = work / "fit" / ("best_stg1.pth" if smoke else "best_stg2.pth")
    reference = fit_export(repo, config, weights, checkpoint, work / "detector.onnx", seed)
    (work / "classes.json").write_text(json.dumps({
        "detector_classes": ["plant_leaf"], "detector": {"output_layout": DETR_LAYOUT},
    }))
    parity(work, reference)
    print("Scratch only. Export SHA-256", digest(work / "detector.onnx"))
