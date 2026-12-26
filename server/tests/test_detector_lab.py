"""Offline checks for the box trial. No weights or upstream repository needed."""

import json

import numpy as np
import pytest
import yaml
from PIL import Image

from tests.test_detector_contract import _graph
from tools.detector_lab import evaluate, prototype


def _dataset(root):
    spec = {"names": ["plant_leaf"], "nc": 1, "path": str(root)}
    for split in ("train", "val"):
        images = root / "images" / split
        labels = root / "labels" / split
        images.mkdir(parents=True)
        labels.mkdir(parents=True)
        spec[split] = f"images/{split}"
        for name, line in (("bg", ""), ("plant", "0 0.5 0.5 0.25 0.5")):
            Image.new("RGB", (200, 100), (70, 120, 0)).save(images / f"{name}.png")
            (labels / f"{name}.txt").write_text(line)
    path = root / "plant_leaf.yaml"
    path.write_text(yaml.safe_dump(spec))
    return path


def test_coco_preparation_preserves_background_and_letterbox(tmp_path):
    source = _dataset(tmp_path / "source")
    work = tmp_path / "scratch"
    cfg = yaml.safe_load(prototype.prepare(source, work, source, smoke=False).read_text())
    assert cfg["num_classes"] == 1 and cfg["remap_mscoco_category"] is False
    for split in ("train", "val"):
        rows = json.loads((work / f"{split}.json").read_text())
        assert len(rows["images"]) == 2
        assert rows["annotations"] == [
            dict(id=1, image_id=2, category_id=0, bbox=[240, 240, 160, 160],
                 area=25600, iscrowd=0)
        ]
        with Image.open(work / split / "2.png") as im:
            assert im.size == (640, 640)
            assert im.getpixel((0, 0)) == (114, 114, 114)
            assert im.getpixel((0, 320)) == (70, 120, 0)
    with pytest.raises(FileExistsError):
        prototype.prepare(source, work, source, smoke=True)


def test_coco_rejects_other_classes(tmp_path):
    source = _dataset(tmp_path / "source")
    (source.parent / "labels/train/plant.txt").write_text("1 0.5 0.5 0.5 0.5")
    with pytest.raises(ValueError, match="single-class"):
        prototype.prepare(source, tmp_path / "scratch", source, smoke=True)


def test_synthetic_parity_and_cpu_timer(tmp_path, monkeypatch):
    monkeypatch.setattr("detector.onnx_intra_op_threads", lambda: 1)
    boxes = np.full((1, 1, 4), .5, dtype=np.float32)
    scores = np.full((1, 1, 1), .39999, dtype=np.float32)
    _graph(tmp_path, {"boxes": boxes, "scores": scores})
    val = tmp_path / "val"
    val.mkdir()
    Image.new("RGB", (128, 128)).save(val / "1.png")
    prototype.parity(tmp_path, lambda x: (boxes, scores))
    with pytest.raises(AssertionError):
        prototype.parity(tmp_path, lambda x: (boxes, scores + .00002))
    stats = evaluate.benchmark(tmp_path, val, repeats=2)
    assert stats["samples"] == 2 and stats["bytes"] > 0 and stats["p95_ms"] > 0


def test_family_accuracy_counts_abstentions_and_requires_groups():
    data = {"mode": "served", "bundle_a": {"bound": True}, "bundle_b": {"bound": True},
            "abstention_a": {}, "abstention_b": {}, "y_true": [0, 1, 1],
            "y_pred_a": [0, 1, -1], "y_pred_b": [-1, -1, 1]}
    with pytest.raises(ValueError, match="family"):
        evaluate.accuracy(data)
    scores = evaluate.accuracy({**data, "group_ids": ["a", "a", "b"]}, draws=200)
    assert scores["families"] == 2 and scores["accuracy_a"] == 2 / 3
    assert scores["delta_a_minus_b"] == 1 / 3
    assert scores["paired_ci95"] == [-1, 1]
