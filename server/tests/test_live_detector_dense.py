"""Small real images and stand-ins only. Never import training frameworks here."""

import hashlib
import json
import math
import os
import random
import runpy
import time
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace as NS

import numpy as np
import pytest
import yaml
from PIL import Image

import bundle
from tools import export_live_detector as exporter
from tools import live_detector_dense as dense


def photo(root, split, stem):
    p = root / "images" / split / f"{stem}.jpg"
    p.parent.mkdir(parents=True, exist_ok=True)
    (root / "labels" / split).mkdir(parents=True, exist_ok=True)
    Image.new("RGB", (200, 100), "white").save(p)
    dense._write_boxes(root, split, stem, [[0.5, 0.5, 0.2, 0.4]])
    return p


def test_zoom_uses_exact_rounded_raster_and_gutters(tmp_path):
    p = photo(tmp_path, "train", "test")
    canvas, boxes = dense._zoom([p] * 4, random.Random(12))
    assert canvas.size == (640, 640)
    for i, (cx, cy, w, h) in enumerate(boxes * 640):
        x, y = 320 * (i % 2), 320 * (i // 2)
        pixels = np.asarray(canvas)[y:y + 320, x:x + 320, 0]
        ys, xs = np.where(pixels == 255)
        width, height = np.ptp(xs) + 1, np.ptp(ys) + 1
        assert 160 <= width <= 304
        assert xs.min() >= 4 and ys.min() >= 4
        np.testing.assert_allclose([cx, cy, w, h], [
            x + xs.min() + width / 2, y + ys.min() + height / 2, width * 0.2, height * 0.4,
        ])


def test_build_only_from_unblocked_groups_and_keep_pseudo_val_private(tmp_path, monkeypatch):
    det = tmp_path / "detector"
    photo(det, "train", "plantdoc_train_1")
    photo(det, "train", "plantdoc_train_2")
    photo(det, "val", "plantdoc_test_3")
    cls = tmp_path / "classification"
    rows = {}

    def add(name, group, split="train", source="supplement_train_only", license_id="cc-by-4.0"):
        p = photo(cls, split, name)
        rows[p] = dict(source=source, plant_id=group, capture_family_id=group, subject_domain="houseplant",
                       diagnosis="healthy", license_id=license_id, license_url="url", creator="a", source_url="p")

    add("held", "plantdoc_train_2", "conformal", "plantdoc")
    add("permanent", "family", "holdout", "supplement")
    add("sibling", "family")
    add("boxed", "used")
    add("unknown", "none", license_id="unknown")
    add("nc", "other", license_id="cc-by-nc")
    add("public", "yes")
    add("same", "yes")
    add("observation", "obs", source="inat", license_id="cc-by")
    root = tmp_path / "dense"
    def pseudo(root, pool, base, cache, report):
        assert {sc["plant_id"] for _, sc in pool} == {"yes", "obs"} and len(pool) == 2
        report.update(pseudo_train=1, pseudo_val=1)
    monkeypatch.setattr(dense, "pseudo_label", pseudo)
    report = {}
    spec = dense.prepare(root, tmp_path, det, cls / "images/train",
                         [cls / "images/holdout", cls / "images/conformal"], {"x": {"group": "used"}},
                         lambda p: p.glob("*.jpg"), rows.get, lambda p: hashlib.sha256(p.name.encode()).hexdigest(),
                         0, None, report, {}, lambda *_: None)
    assert report["plantdoc_train"] == report["zoom_val"] == 1
    assert {p.stem for p in (root / "images/train").iterdir()} == {"plantdoc_train_1", "zoom_00000"}
    assert yaml.safe_load(spec.read_text())["train"] == "images/train"
    assert not list(root.rglob("data.yaml"))


def test_filter_requires_distinct_plausible_leaves_and_local_agreement():
    leaves = np.array([[x, y, 0.1, 0.1] for x in (0.25, 0.75) for y in (0.25, 0.75)])
    boxes = np.vstack([leaves, leaves[0], [0.5, 0.5, 0.9, 0.9]])
    def check(base=(), confidence=0.8, plant=0.5):
        return dense.filter_pseudo(boxes, np.array([confidence] * 5 + [0.1]),
                                   np.array([0.] * 5 + [plant]), np.asarray(base), (100, 100))
    np.testing.assert_allclose(check(), leaves)
    assert check([[20, 20, 30, 30]]) is not None
    assert check([[0, 0, 5, 5]]) is None
    assert check(confidence=0.2) is None
    assert check(plant=0.1) is None
    boxes[1, 2] = 0.001
    assert check() is None


def test_graph_size_matching_boundaries_one_to_one_and_paired_interval():
    sides = np.array([10, 16, 32, 64, 80])
    xy = np.array([[100, 100], [200, 100], [300, 100], [400, 100], [500, 100]])
    boxes = np.column_stack((xy, sides, sides)) / 640
    preds = np.column_stack((xy - sides[:, None] / 2, xy + sides[:, None] / 2))
    old = dense.match(boxes, preds[1:], (640, 640), 640)
    new = dense.match(boxes, np.vstack([preds, preds]), (640, 640), 640)
    assert old[0].tolist() == [0, 1, 2, 1]
    assert new.tolist() == [[1, 1, 2, 1]] * 2
    assert dense.match(boxes, preds, (640, 640), 320)[1].tolist() == [2, 1, 2, 0]
    assert dense.paired_interval(old[None], new[None], 0)["under32"] == [0.5, 0.5]


@pytest.mark.parametrize("reason", [None, "loss", "tie", "missing", "failure"])
def test_notebook_gate_routes_only_live_export_and_persists(tmp_path, monkeypatch, reason):
    cells = ["".join(c["source"]) for c in json.loads(
        (Path(__file__).parents[1] / "train_notebook.ipynb").read_text())["cells"]]
    code = cells[8]
    validation = code[code.index("def _validate_live_detector("):code.index("def _detector_heldout_plantdoc_ids(")]
    stage = code[code.index("# A reuse hit still copies"):code.index("_probe_start =")]
    persist = cells[14][cells[14].index("if globals().get('LIVE_DETECTOR_EXPORT', False):"):
                        cells[14].index("Path('models/classes.json').write_text")]
    base = tmp_path / "detector.pt"
    base.write_bytes(b"stage1")
    (tmp_path / "unused").write_text("{}")
    server = base.with_suffix(".onnx")
    server.write_bytes(b"server")
    logs, exports, calls = [], [], []
    candidate = tmp_path / "live_dense/run/fit/weights/last.pt"

    class Fake:
        def __init__(self, path):
            self.path = Path(path)

        def train(self, **kw):
            assert self.path == base and kw["imgsz"] == 640 and kw["mosaic"] == 0
            if reason == "failure":
                raise ValueError("unavailable")
            candidate.parent.mkdir(parents=True)
            candidate.touch()
            self.trainer = NS(last=candidate)

        def val(self, imgsz, **kwargs):
            calls.append((self.path, imgsz))
            recall = 0.72 if self.path == base else (0.70 if reason == "loss" else 0.71)
            if reason == "missing" and self.path != base:
                recall = math.nan
            return NS(box=NS(mp=1, mr=recall, map=1, map50=1))

    def compare(root, models, seed, report, log):
        report["zoom_val"] = {"640": {name: {"under32": dense._recall(tp, 10)}
                                     for name, tp in (("stage1", 1), ("dense", 1 if reason == "tie" else 2))}}
        report["zoom_val"]["640"]["paired_delta_95"] = {"under32": [0.0, 0.0] if reason == "tie" else [0.05, 0.15]}

    def compare_original(det, models, seed, report, log):
        assert det == tmp_path and set(models) == {"stage1", "dense"}
        tp = {"stage1": 720, "dense": 700 if reason == "loss" else 715}
        report["original_val_phone"] = {size: {name: dense._recall(tp[name], 1000) for name in tp}
                                        for size in ("320", "640")}
    monkeypatch.setattr(runpy, "run_path", lambda p: dict(prepare=lambda *args: "dense.yaml",
                        plantdoc_license=lambda revision: "cc-by-4.0", compare=compare,
                        compare_original=compare_original, gate=dense.gate, TOLERANCE=0.01))
    ns = dict(LIVE_DETECTOR_EXPORT=True, LIVE_DETECTOR_DENSE=True, DETECTOR_ARCH="yolov8n",
              _MODEL_STAGE=tmp_path, ROOT=tmp_path, RUN_ID="run", _live_export_tool=lambda: Path("export.py"),
              sha256_file=lambda p: "digest", SUPPLEMENT_BOXES_INDEX=tmp_path / "unused",
              _HF_RESOLVED_REVISIONS={"agyaatcoder/PlantDoc": {"resolved_commit": "revision"}},
              _KAGGLE_RESOLVED_REVISIONS={}, _phash_file=None, read_sidecar=None, iter_images=None,
              TRAIN_ROOT=None, SPLIT_ROOTS=(), SEED=0, DETECTOR_DATA_ROOT=tmp_path, yaml_path=tmp_path / "data.yaml",
              json=json, os=os, Path=Path, time=time, math=math, _det_args={"workers": 1}, patched="plant_leaf.yaml",
              _live_detector_state=nullcontext, YOLO=Fake, MODEL_VERSION="test", log_run=logs.append,
              torch=NS(cuda=NS(empty_cache=lambda: None), backends=NS(cudnn=NS()),
                       use_deterministic_algorithms=lambda *a, **k: None),
              determinism_state=lambda: dict(deterministic_algorithms=True, warn_only=False,
                                             cudnn_deterministic=True, cudnn_benchmark=False),
              _export_live_detector_profile=lambda src, dest, origin="stage1": exports.append((src, dest, origin)),
              final_metrics={}, model_card={"metrics_by_split": {}})
    exec(validation + stage + persist, ns)
    choice = "dense" if reason is None else "stage1"
    assert exports == [(candidate if reason is None else base, tmp_path / "live", choice)]
    assert calls == [(path, size) for path in ([base] if reason == "failure" else [base, candidate])
                     for size in (320, 640)]
    assert base.read_bytes() == b"stage1" and server.read_bytes() == b"server"
    report = ns["final_metrics"]["live_detector_dense"]
    assert report["selected"] == choice and report["reason"]
    assert report == ns["model_card"]["metrics_by_split"]["live_detector_dense"]
    assert report["original_val"][choice] == ns["LIVE_DETECTOR_VAL"]
    assert any(log["phase"] == "live_dense_gate" and log["selected"] == choice for log in logs)
    json.dumps(report, allow_nan=False)


def test_checkpoint_bound_to_each_size_by_exporter_and_server(tmp_path):
    digests = {}
    for size in (320, 640):
        body = str(size).encode()
        (tmp_path / f"detector_{size}.tflite").write_bytes(body)
        digests[str(size)] = hashlib.sha256(body).hexdigest()
    classes = exporter.build_classes("test", digests, checkpoint="dense")
    (tmp_path / "classes.json").write_text(json.dumps(classes))
    manifest = exporter.build_manifest(tmp_path, classes)
    (tmp_path / "live_manifest.json").write_text(json.dumps(manifest))
    assert bundle.verify_live_profile(tmp_path) == manifest
    for size in (320, 640):
        training = manifest["models"][str(size)]["classes"]["training"]
        assert training["checkpoint"] == "dense" and training["img_size"] == size


def test_pseudo_selection_and_paired_diagnostics_with_silent_base(tmp_path):
    pool = [(photo(tmp_path, "pool", str(i)), {"source": "inat", "license_id": "cc0"}) for i in range(6)]
    for split in ("train", "pseudo_val", "zoom_val"):
        for kind in ("images", "labels"):
            (tmp_path / kind / split).mkdir()
    dense.synthesize(tmp_path, "zoom_val", [pool[0][0]], 1)
    boxes = np.array([[x, y, 0.1, 0.2] for y in (0.25, 0.75) for x in (0.25, 0.75)] + [[0.5, 0.5, 1, 1]])
    scores = np.array([[0.55, 0.01]] * 4 + [[0.1, 0.8]])

    def infer(photos):
        return [boxes] * len(photos), np.stack([scores] * len(photos))

    class Predictions:
        def __init__(self, value):
            self.value = np.array(value).reshape(-1, 4)
            self.xyxy = NS(cpu=lambda: NS(numpy=lambda: self.value))

        def __len__(self):
            return len(self.value)

    class Detector:
        def __init__(self, preds):
            self.boxes = Predictions(preds)

        def predict(self, paths, **kw):
            assert kw["rect"] is False
            assert (kw["conf"], kw["iou"], kw["max_det"]) == (
                exporter.DEFAULT_SCORE_THRESHOLD, exporter.DEFAULT_NMS_IOU, exporter.DEFAULT_MAX_DETECTIONS)
            return [NS(path=p, boxes=self.boxes, orig_shape=(100, 200)) for p in paths]

    report, logs = {}, []
    old, new = Detector([]), Detector([[40, 15, 60, 35]])
    dense.pseudo_label(tmp_path, pool, old, infer, report)
    assert (report["pseudo_train"], report["pseudo_val"], report["accepted_on_silent_base"]) == (4, 2, 6)
    train = {p.stem for p in (tmp_path / "images/train").iterdir()}
    val = {p.stem for p in (tmp_path / "images/pseudo_val").iterdir()}
    assert len(train) == 4 and len(val) == 2 and train.isdisjoint(val)
    dense.compare(tmp_path, {"stage1": old, "dense": new}, 1, report, logs.append)
    assert len(logs) == 4
    for size in ("320", "640"):
        row = report["pseudo_val"][size]
        assert row["stage1"]["zero_match_frames"] == 2 and row["dense"]["zero_match_frames"] == 0
        assert row["dense"]["recall"] == 0.25 and row["dense"]["boxes"] == 8
    json.dumps(report, allow_nan=False)


def test_archive_rights_are_scoped_to_the_verified_source():
    sc = dict(source="kaggle_ornamental", plant_id="1")
    slug = "ornamental-plant-diseases-master-dataset"
    p = Path(f"orn_{slug[:24]}_aloe_healthy_1.jpg")
    assert dense._archive_rights(p, sc, None)["license_id"] == "cc0"
    assert dense._archive_rights(Path("orn_other_aloe.jpg"), sc, None) is None
    assert dense._archive_rights(Path(p.stem + "_aug.jpg"), sc, None) is None
    assert dense._archive_rights(p, {**sc, "source": "kaggle_houseplant"}, None) is None


def _gate_report(stage1_tp, dense_tp, interval, dense_recall=0.72, ultralytics_recall=0.72):
    def zoom(tp):
        return {"under32": {"boxes": 400, "tp": tp, "recall": tp / 400}}

    def phone(recall, boxes=1000):
        return {"tp": round(recall * boxes), "boxes": boxes, "recall": recall}

    return {
        # Ultralytics' best-F1 operating point: reported, never the recall check.
        "original_val": {"stage1": {"320": {"recall": 0.64}, "640": {"recall": 0.72}},
                         "dense": {"320": {"recall": 0.64}, "640": {"recall": ultralytics_recall}}},
        "original_val_phone": {"320": {"stage1": phone(0.64), "dense": phone(0.64)},
                               "640": {"stage1": phone(0.72), "dense": phone(dense_recall)}},
        "zoom_val": {"640": {"stage1": zoom(stage1_tp), "dense": zoom(dense_tp), "paired_delta_95": {"under32": interval}}},
    }


@pytest.mark.parametrize(
    ("stage1_tp", "dense_tp", "interval", "dense_recall", "ultralytics_recall", "selected"),
    [
        (120, 180, [0.08, 0.22], 0.72, 0.72, True),
        (120, 123, [-0.01, 0.025], 0.72, 0.72, False),  # a few boxes: the interval reaches zero
        (120, 123, None, 0.72, 0.72, False),
        (120, 180, [0.08, 0.22], 0.70, 0.72, False),  # loses more than 0.01 recall at the phone's settings
        (120, 120, [0.0, 0.0], 0.72, 0.72, False),
        (120, 180, [0.08, 0.22], 0.715, 0.705, True),  # live4: Ultralytics' -0.015 alone no longer rejects
        (120, 180, [0.08, 0.22], 0.70, 0.73, False),  # nor does its gain admit a phone-settings loss
    ],
)
def test_gate_selects_dense_only_for_a_significant_small_leaf_gain(
        stage1_tp, dense_tp, interval, dense_recall, ultralytics_recall, selected):
    reason = dense.gate(_gate_report(stage1_tp, dense_tp, interval, dense_recall, ultralytics_recall))
    assert (reason is None) is selected


def test_gate_needs_phone_settings_and_equal_denominators():
    report = _gate_report(120, 180, [0.08, 0.22])
    del report["original_val_phone"]
    assert dense.gate(report) == "missing original validation at phone settings"
    report = _gate_report(120, 180, [0.08, 0.22])
    report["original_val_phone"]["640"]["dense"]["boxes"] = 999
    assert dense.gate(report) == "different original denominators"
    report = _gate_report(120, 180, [0.08, 0.22])
    report["original_val"]["dense"]["640"] = {"skipped": True}
    assert dense.gate(report) == "missing original validation"


def test_original_val_at_phone_settings_counts_background_predictions(tmp_path):
    leaf = photo(tmp_path, "val", "plantdoc_test_1")  # one leaf at pixels (80, 30, 120, 70)
    background = tmp_path / "images/val/bg_1.jpg"
    Image.new("RGB", (200, 100), "black").save(background)
    (tmp_path / "labels/val/bg_1.txt").write_text("")

    class Predictions:
        def __init__(self, value):
            self.value = np.array(value, dtype=float).reshape(-1, 4)
            self.xyxy = NS(cpu=lambda: NS(numpy=lambda: self.value))

    class Detector:
        def __init__(self, on_leaf, on_background):
            self.boxes = {leaf.name: on_leaf, background.name: on_background}

        def predict(self, paths, **kw):
            assert (kw["conf"], kw["iou"], kw["max_det"]) == (
                exporter.DEFAULT_SCORE_THRESHOLD, exporter.DEFAULT_NMS_IOU, exporter.DEFAULT_MAX_DETECTIONS)
            return [NS(path=p, boxes=Predictions(self.boxes[Path(p).name]), orig_shape=(100, 200)) for p in paths]

    report, logs = {}, []
    models = {"stage1": Detector([], []), "dense": Detector([[80, 30, 120, 70]], [[10, 10, 50, 50]])}
    dense.compare_original(tmp_path, models, 0, report, logs.append)
    assert [log["split"] for log in logs] == ["original_val_phone"] * 2
    for size in ("320", "640"):
        row = report["original_val_phone"][size]
        assert (row["stage1"]["images"], row["stage1"]["boxes"], row["stage1"]["recall"]) == (2, 1, 0.0)
        assert row["stage1"]["precision"] is None and row["stage1"]["zero_match_frames"] == 2
        assert (row["dense"]["recall"], row["dense"]["predictions"], row["dense"]["precision"]) == (1.0, 2, 0.5)
        assert row["paired_delta_95"]["all"] == [1.0, 1.0]
    json.dumps(report, allow_nan=False)
